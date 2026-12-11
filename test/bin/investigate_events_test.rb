require "minitest/autorun"
require "open3"
require "csv"
require "tempfile"

class InvestigateEventsCliTest < Minitest::Test
  def test_csv_record_numbers_are_preserved_across_all_report_sections
    stdout, stderr, status = run_cli("--date", "3/10/2026", "--duplicates", "--invalid")

    assert status.success?, stderr
    assert_equal [2, 4, 5, 7], stdout.scan(/^\s*(\d+) \|/).flatten.map(&:to_i)
    assert_includes stdout, "row 2 | 3/10/2026 | Festa"
    assert_includes stdout, "row 4 | 03/10/2026 | Festa"
    assert_includes stdout, "row 5: Preço inválido"
    assert_includes stdout, "Showing 4 of 4 matching events (5 records in the CSV)."
    refute_includes stdout, "Outro dia"
  end

  def test_zero_padded_date_filter_selects_same_records
    stdout, stderr, status = run_cli("--date", "03/10/2026")

    assert status.success?, stderr
    assert_equal [2, 4, 5, 7], stdout.scan(/^\s*(\d+) \|/).flatten.map(&:to_i)
  end

  def test_malformed_date_filters_fail_before_reading_the_csv
    ["03/10/26", "03/10/2026junk", "03/10/2026\njunk", "31/02/2026"].each do |date|
      stdout, stderr, status = run_cli("--date", date, "--duplicates", "--invalid", expect_no_read: true)

      refute status.success?, "Expected #{date.inspect} to fail"
      assert_includes stderr, "Invalid --date"
      assert_empty stdout
    end
  end

  def test_duplicate_event_ids_fail_before_printing_a_report
    csv = CSV.read(File.expand_path("../fixtures/inspection_events.csv", __dir__))
    id = "40000000-0000-4000-8000-000000000001"
    Tempfile.create(["duplicate-ids", ".csv"]) do |file|
      file.write(CSV.generate_line(csv.first))
      csv.drop(1).reject { |row| row.all?(&:nil?) }.first(2).each do |row|
        file.write(CSV.generate_line([*row[0...-1], id]))
      end
      file.flush

      stdout, stderr, status = run_cli("--invalid", file: file.path)

      refute status.success?
      assert_includes stderr, "Invalid row width or event ID"
      assert_empty stdout
    end
  end

  private

  def run_cli(*arguments, expect_no_read: false, file: nil)
    command = [
      "bundle", "exec", "ruby",
      File.expand_path("../../bin/investigate_events", __dir__),
      "--file", file || File.expand_path(expect_no_read ? "missing.csv" : "../fixtures/inspection_events.csv", __dir__),
      *arguments
    ]
    Open3.capture3(*command)
  end
end
