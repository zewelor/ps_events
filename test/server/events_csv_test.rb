require "minitest/autorun"
require_relative "../test_helper"
require_relative "../../lib/server/events_csv"

class EventsCsvTest < Minitest::Test
  include WebMock::API

  URL = "https://api.github.com/repos/example/events/contents/events.csv"
  HEADERS = %w[added_at submitted_by name start_date start_time end_date end_time location description category organizer email phone price image link_1 link_2 link_3 link_4 unused event_id].freeze
  SHA = "a" * 40

  def setup
    @store = EventsCsv.new(github: GitHubService.new(token: "test", repo: "example/events"))
    @contents = CSV.generate_line(HEADERS, row_sep: "\r\n")
    @get = stub_request(:get, "#{URL}?ref=main").to_return(body: JSON.generate(
      type: "file", path: "events.csv", encoding: "base64", sha: SHA, content: Base64.strict_encode64(@contents)
    ))
  end

  def test_append_uses_snapshot_sha_and_preserves_existing_bytes
    snapshot = @store.read
    row = {"name" => "Concerto", "start_date" => "3/10/2026", "description" => "Dia um\nDia dois", "phone" => "+351 291 123 456"}
    put = stub_request(:put, URL).with do |request|
      payload = JSON.parse(request.body)
      csv = Base64.strict_decode64(payload.fetch("content"))
      saved = CSV.parse(csv, headers: true).first
      payload.fetch("sha") == SHA && payload.fetch("branch") == "main" &&
        csv.start_with?(@contents) && saved.to_h.slice(*row.keys) == row && saved["unused"].nil? &&
        saved["event_id"].match?(/\A[0-9a-f-]{36}\z/)
    end.to_return(status: 200, body: JSON.generate(content: {sha: "b" * 40}))

    ref = @store.append(snapshot, row)

    assert_equal "event:#{snapshot.rows.last.last}", ref
    assert_equal "b" * 40, snapshot.sha
    assert_requested @get
    assert_requested put
  end

  def test_conflicting_update_keeps_the_snapshot_and_fails_visibly
    snapshot = @store.read
    put = stub_request(:put, URL).to_return(status: 409)

    assert_raises(RuntimeError) { @store.append(snapshot, {"name" => "Concerto"}) }

    assert_empty snapshot.rows
    assert_equal SHA, snapshot.sha
    assert_requested put, times: 1
  end
end
