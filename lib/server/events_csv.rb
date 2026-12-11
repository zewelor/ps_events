require "csv"
require "securerandom"
require_relative "github_service"
require_relative "event_investigator"

class EventsCsv
  PATH = "events.csv"
  ID_COLUMN = "event_id"
  EVENT_ID = /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/
  REQUIRED_COLUMNS = [*EventInvestigator::SCHEMA_KEY_BY_COLUMN.keys, "added_at", "submitted_by", "image", ID_COLUMN].freeze
  Snapshot = Struct.new(:headers, :rows, :sha, :contents)

  def initialize(github: nil)
    @github = github
  end

  def read
    file = github.read_file(PATH)
    raise "Cannot read #{PATH} from GitHub" unless file && file["encoding"] == "base64"

    contents = Base64.strict_decode64(file.fetch("content").delete("\n")).force_encoding(Encoding::UTF_8)
    self.class.parse(contents, sha: file.fetch("sha"))
  end

  def self.parse(contents, sha: nil)
    headers, *rows = CSV.parse(contents.delete_prefix("\uFEFF"), skip_blanks: true)
    unless headers && (REQUIRED_COLUMNS - headers).empty? && headers.uniq.size == headers.size
      raise "Missing or duplicate columns in #{PATH}"
    end
    id_column = headers.index(ID_COLUMN)
    events = rows.reject { |row| row.all? { |value| value.to_s.strip.empty? } }
    ids = events.map { |row| row[id_column] }
    unless rows.all? { |row| row.size == headers.size } && ids.all? { |id| EVENT_ID.match?(id) } && ids.uniq.size == ids.size
      raise "Invalid row width or event ID in #{PATH}"
    end

    Snapshot.new(headers, rows, sha, contents)
  end

  def append(snapshot, columns)
    id = SecureRandom.uuid
    row = snapshot.headers.map { |header| columns[header] }
    row[snapshot.headers.index(ID_COLUMN)] = id
    separator = snapshot.contents.lines.first.end_with?("\r\n") ? "\r\n" : "\n"
    prefix = snapshot.contents.end_with?("\n") ? snapshot.contents : snapshot.contents + separator
    contents = prefix + CSV.generate_line(row, row_sep: separator)
    sha = github.replace_file(PATH, contents, sha: snapshot.sha, message: "Add event #{id}")

    snapshot.contents = contents
    snapshot.sha = sha
    snapshot.rows << row
    "event:#{id}"
  end

  private

  def github
    @github ||= GitHubService.new
  end
end
