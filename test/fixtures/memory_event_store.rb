# In-memory store for tests of the validation, matching, and HTTP contracts.
class MemoryEventStore
  HEADERS = %w[added_at submitted_by name start_date start_time end_date end_time location description category organizer email phone price image link_1 link_2 link_3 link_4 event_id].freeze
  Snapshot = Struct.new(:headers, :rows)

  attr_reader :rows, :reads
  attr_accessor :headers, :read_error, :append_failure_after

  def initialize
    @rows = []
    @reads = 0
    @headers = HEADERS.dup
  end

  def read
    @reads += 1
    raise read_error if read_error

    Snapshot.new(headers, rows.map(&:dup))
  end

  def append(_snapshot, values)
    raise "Write failed" if append_failure_after && rows.length >= append_failure_after

    id = (rows.length + 1).to_s
    rows << headers.map { |header| (header == "event_id") ? id : values[header] }
    "event:#{id}"
  end

  def seed(event)
    columns = EventDuplicateCheck::FIELD_COLUMNS.to_h { |field, header| [header, event[field].to_s] }
    append(nil, columns)
  end
end
