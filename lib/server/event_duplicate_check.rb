require "digest"
require "uri"
require_relative "event_validation"
require_relative "ocr/places"
require_relative "event_investigator"

# One live snapshot per ingestion request, updated only after confirmed appends.
class EventDuplicateCheck
  Unavailable = Class.new(StandardError)
  FIELD_COLUMNS = EventInvestigator::SCHEMA_KEY_BY_COLUMN.invert.freeze
  REQUIRED_COLUMNS = [*FIELD_COLUMNS.values, "added_at", "submitted_by", "image"].freeze
  LINK_FIELDS = %i[event_link1 event_link2 event_link3 event_link4].freeze
  ANCILLARY_FIELDS = [:contact_email, :contact_tel, *LINK_FIELDS].freeze
  PROGRAMME_ENTRY_FIELDS = %i[name start_date start_time end_date end_time location category].freeze
  PROGRAMME_LINKING_WORDS = %w[a as com e o os].freeze
  CLOCK_TIME = /\A(?:[01]\d|2[0-3]):[0-5]\d\z/
  DESCRIPTION_TIMES = /\b(\d{1,2})[[:blank:]]*(?:h(?:[[:blank:]]*([0-5]\d))?|:[[:blank:]]*([0-5]\d))\b/
  ORGANIZER_PLACEHOLDERS = [
    "n d", "a anunciar", "nao divulgado", "nao divulgada", "sem organizador",
    *Ocr::Places::PLACEHOLDERS, *Ocr::Places::GENERIC_ISLAND_NAMES
  ].freeze
  CATEGORY_KEYS = EventValidation::SCHEMA.dig("properties", "category", "enum").map { |name| Ocr::Places.folded_key(name) }.freeze

  # These four venues are separate sites. Other catalogue entries can name a room,
  # its building or the surrounding square and cannot establish separation.
  SEPARATE_VENUES = [
    "Auditório da Câmara Municipal", "Biblioteca Municipal do Porto Santo",
    "Hotel The Navigator Colombus", "Porto Santo Golfe"
  ].freeze

  def initialize(headers:, rows:, source_programme: [])
    missing = REQUIRED_COLUMNS - Array(headers)
    raise "Missing event columns: #{missing.join(", ")}" if missing.any?
    raise "Duplicate event columns" unless headers.uniq.size == headers.size

    @source_programme = source_programme.to_h do |entry|
      source = canonical(entry.fetch(:event))
      details = entry.fetch(:printed_entry)["details"].to_s.gsub("\\n", "\n").lines
      [source.values_at(*PROGRAMME_ENTRY_FIELDS), [source, details]]
    end
    @records = rows.filter_map do |row|
      next if row.all? { |value| value.to_s.strip.empty? }

      columns = headers.zip(row).to_h
      event = FIELD_COLUMNS.to_h { |field, column| [field, columns[column].to_s] }
      {event: event, canonical: canonical(event), reference: "event:#{columns.fetch("event_id")}"}
    end
  rescue => e
    raise Unavailable, "Cannot check existing events: #{e.message}"
  end

  def check(event, distinct_from: [])
    incoming = canonical(event)
    equivalent = @records.find { |record| covered?(incoming, record[:canonical]) }
    return {status: "skipped", existing_row: equivalent[:reference]} if equivalent

    incoming_place = known_place(incoming)
    candidates = @records.filter_map do |record|
      stored = record[:canonical]
      same_day = incoming[:start_date] == stored[:start_date]
      overlapping = incoming[:start_date] <= stored[:end_date] && stored[:start_date] <= incoming[:end_date]
      next unless same_day || overlapping

      stored_place = known_place(stored)
      candidate = if same_day
        !distinct_same_day?(incoming, stored, incoming_place, stored_place)
      else
        same_known_value?(incoming, stored, :location) || (incoming_place && incoming_place == stored_place)
      end
      next unless candidate
      next if !same_day && distinct_crossing?(incoming, stored)

      fingerprint = Digest::SHA256.hexdigest(JSON.generate([incoming, stored, record[:reference]]))
      next if distinct_from.include?(fingerprint)

      {
        reference: record[:reference], fingerprint: fingerprint, event: record[:event],
        differences: FIELD_COLUMNS.keys.select { |field| incoming[field] != stored[field] }
      }
    end
    return if candidates.empty?

    {status: "conflict", event: event, candidates: candidates}
  end

  def record_added(event, reference)
    @records << {event: event, canonical: canonical(event), reference: reference}
  end

  private

  def known_place(event)
    Ocr::Places.alias_map_folded[Ocr::Places.folded_key(event[:location])]
  end

  def distinct_same_day?(incoming, stored, incoming_place, stored_place)
    return true if distinct_single_day_events?(incoming, stored)

    return false unless incoming_place != stored_place && [incoming_place, stored_place].all? { |place| SEPARATE_VENUES.include?(place) }
    return false if stored[:category].empty? || Ocr::Places.folded_key(incoming[:category]) == Ocr::Places.folded_key(stored[:category])
    organizer = Ocr::Places.folded_key(incoming[:organizer])
    return false if same_known_value?(incoming, stored, :organizer) || (!organizer.empty? && organizer == Ocr::Places.folded_key(stored[:organizer]))

    !shared_details?(incoming, stored) && distinct_titles?(incoming, stored)
  end

  def distinct_single_day_events?(incoming, stored)
    events = [incoming, stored]
    return false unless events.all? { |event| event[:start_date] == event[:end_date] && CLOCK_TIME.match?(event[:start_time]) }

    # A later start can belong to the earlier programme when the advertised times overlap.
    earlier, later = events.sort_by { |event| event[:start_time] }
    return false if CLOCK_TIME.match?(earlier[:end_time]) && later[:start_time] < earlier[:end_time]

    category, stored_category = events.map { |event| Ocr::Places.folded_key(event[:category]) }
    return false unless category != stored_category && CATEGORY_KEYS.include?(category) && CATEGORY_KEYS.include?(stored_category)

    distinct_titles?(incoming, stored) && !shared_details?(incoming, stored) &&
      (single_day_organizers?(incoming, stored) || separate_programme_entries?(incoming, stored))
  end

  def separate_programme_entries?(incoming, stored)
    return false unless incoming[:organizer].empty? && stored[:organizer].empty? && same_known_value?(incoming, stored, :location)

    incoming_source, incoming_details = @source_programme[incoming.values_at(*PROGRAMME_ENTRY_FIELDS)]
    stored_source, stored_details = @source_programme[stored.values_at(*PROGRAMME_ENTRY_FIELDS)]
    return false unless incoming_source && stored_source

    # A full repeated line can be spillover from the neighbouring slot. A shared
    # performer may still be credited with distinct wording under each slot.
    return false if programme_detail_keys(incoming_details).intersect?(programme_detail_keys(stored_details))

    matches_programme_entry?(incoming, stored, incoming_source, incoming_details) &&
      matches_programme_entry?(stored, incoming, stored_source, stored_details)
  end

  def programme_detail_keys(lines)
    lines.map { |line| Ocr::Places.folded_key(line) }.reject(&:empty?)
  end

  def mentions_start_time?(description, start_time)
    description.scan(DESCRIPTION_TIMES).any? do |hour, h_minutes, colon_minutes|
      "#{hour.rjust(2, "0")}:#{h_minutes || colon_minutes || "00"}" == start_time
    end
  end

  def matches_programme_entry?(event, other, source_event, detail_lines)
    printed_details = canonical_text(detail_lines.join(" "))
    return false if mentions_start_time?(event[:description], other[:start_time]) || mentions_start_time?(printed_details, other[:start_time])

    other_title = Ocr::Places.folded_key(other[:name])
    return false if " #{Ocr::Places.folded_key(printed_details)} ".include?(" #{other_title} ")

    description = review_description(event[:description])
    printed = review_description("#{source_event[:name]} #{printed_details}")
    return true if description == printed
    return false unless event[:description] == source_event[:description]

    # A shared OCR summary can still cover an umbrella programme. Permit only
    # connective wording and an ordered selection of the words printed for this slot.
    words = description.join(" ").split - PROGRAMME_LINKING_WORDS
    printed.join(" ").split.each { |word| words.shift if word == words.first }
    words.empty?
  end

  def single_day_organizers?(incoming, stored)
    organizers = [incoming, stored].map { |event| Ocr::Places.folded_key(event[:organizer]) }
    return distinct_organizers?(incoming, stored) unless organizers.one?(&:empty?)

    organizer = organizers.find { |name| !name.empty? }
    organizer = organizer.sub(/\Aorganiz(?:acao|ador)(?: |\z)/, "")
    organizer.match?(/[a-z]/) && !ORGANIZER_PLACEHOLDERS.include?(organizer)
  end

  def distinct_crossing?(incoming, stored)
    earlier, later = [incoming, stored].sort_by { |event| event[:start_date] }
    return false unless earlier[:start_date] < later[:start_date] &&
      later[:start_date] < earlier[:end_date] && earlier[:end_date] < later[:end_date]

    distinct_organizers?(incoming, stored) &&
      !shared_details?(incoming, stored) && distinct_titles?(incoming, stored, crossing: true)
  end

  def distinct_organizers?(incoming, stored)
    organizer, stored_organizer = [incoming, stored].map { |event| Ocr::Places.folded_key(event[:organizer]) }
    return false if [organizer, stored_organizer].any? { |name| Ocr::Places::PLACEHOLDERS.include?(name) }
    return false if organizer.include?(stored_organizer) || stored_organizer.include?(organizer)

    words, stored_words = [organizer, stored_organizer].map { |name| name.scan(/\b[a-z]{4,}\b/) }
    words.any? && stored_words.any? && (words & stored_words).empty?
  end

  def shared_details?(incoming, stored)
    return true if %i[description start_time contact_email].any? { |field| same_known_value?(incoming, stored, field) }

    phone = review_phone(incoming[:contact_tel])
    return true if !phone.empty? && phone == review_phone(stored[:contact_tel])
    return true if (review_links(incoming) & review_links(stored)).any?

    description, stored_description = [incoming, stored].map { |event| review_description(event[:description]) }
    return false if description.empty? || stored_description.empty?

    text = " #{description.join(" ")} "
    stored_text = " #{stored_description.join(" ")} "
    text.include?(stored_text) || stored_text.include?(text)
  end

  def distinct_titles?(incoming, stored, crossing: false)
    # Shared title words can identify a correction; a programme may name its item only in the description.
    title = Ocr::Places.folded_key(incoming[:name])
    stored_title = Ocr::Places.folded_key(stored[:name])
    return false if title.empty? || stored_title.empty? || title == stored_title
    return false if Ocr::Places.folded_key(stored[:description]).include?(title) ||
      Ocr::Places.folded_key(incoming[:description]).include?(stored_title)

    if crossing
      return false if title == "exposicao" || stored_title == "exposicao"
      if title.start_with?("exposicao ") && stored_title.start_with?("exposicao ")
        title = title.delete_prefix("exposicao ")
        stored_title = stored_title.delete_prefix("exposicao ")
      end
      return (title.split & stored_title.split).empty?
    end

    (title.split & stored_title.split).none? { |word| word.size >= 4 }
  end

  def review_links(event)
    links = event.values_at(*LINK_FIELDS).reject(&:empty?)
    links.concat(event[:description].scan(%r{https?://[^\s<>"«»“”]+}i).map { |link| link.sub(/[.,;!?)\]]+\z/, "") })
    links.map { |link| review_url(link) }
  end

  def review_url(link)
    URI.parse(link).normalize.to_s
  rescue URI::Error
    link # Older rows and the input schema can contain non-URI text.
  end

  def review_description(value)
    value.split(%r{(https?://\S+)}i).map.with_index do |part, index|
      index.odd? ? review_url(part) : part.unicode_normalize(:nfd).gsub(/\p{Mn}/, "").scan(/[[:alnum:]]+/).join(" ")
    end.reject(&:empty?)
  end

  # Local Portuguese numbers may be printed with either international prefix.
  def review_phone(value)
    value.delete_prefix("'").delete_suffix("'").delete(" ()-").sub(/\A00/, "+").sub(/\A\+351(?=\d{9}\z)/, "")
  end

  def same_known_value?(incoming, stored, field)
    !incoming[field].empty? && incoming[field] == stored[field]
  end

  def same_name?(incoming, stored)
    incoming.gsub(/(?<=\d)\.(?=[ºª])/, "") == stored.gsub(/(?<=\d)\.(?=[ºª])/, "")
  end

  def covered?(incoming, stored)
    incoming.all? do |field, value|
      value == stored[field] ||
        (ANCILLARY_FIELDS.include?(field) && value.empty?) ||
        (field == :name && same_name?(value, stored[field]))
    end
  end

  def canonical(event)
    FIELD_COLUMNS.to_h do |field, _|
      value = event[field].to_s
      value = event[:start_date].to_s if field == :end_date && value.strip.empty?
      normalized = if %i[start_date end_date].include?(field)
        raise "Invalid stored date: #{value.inspect}" unless EventValidation::DATE_PATTERN.match?(value)

        Date.strptime(value, "%d/%m/%Y").iso8601
      elsif field.to_s.start_with?("event_link")
        value.strip # URL paths are case-sensitive.
      else
        canonical_text(value)
      end
      [field, normalized]
    end
  end

  def canonical_text(value)
    text = value.unicode_normalize(:nfc).strip.gsub(/[[:space:]]+/, " ")
    # URL paths can also appear inside descriptions, not only link fields.
    text.split(%r{(https?://\S+)}i).map.with_index { |part, index| index.odd? ? part : part.downcase }.join
  end
end
