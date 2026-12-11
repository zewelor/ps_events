ENV["APP_ENV"] = "test"

require "minitest/autorun"
require "rack/test"
require_relative "../test_helper"
require_relative "../../bin/server"
require_relative "../fixtures/memory_event_store"

class OcrImageLifecycleTest < Minitest::Test
  include Rack::Test::Methods

  def app
    Sinatra::Application
  end

  def setup
    TestHelper.setup_network_blocking
    @settings = [app.settings.environment, app.settings.event_store]
    app.set :environment, :test
    app.set :event_store, MemoryEventStore.new
    @paths = []
    @ocr_temp_dirs = Dir.glob(File.join(Dir.tmpdir, "ocr_source_*"))
    @source = File.expand_path("../fixtures/ocr_events.png", __dir__)
    @original_key = RubyLLM.config.openai_api_key
    RubyLLM.config.openai_api_key = "offline-test-key"
  end

  def teardown
    assert_equal @ocr_temp_dirs, Dir.glob(File.join(Dir.tmpdir, "ocr_source_*")), "Prepared OCR images leaked"
    @paths.each { |path| File.unlink(path) if File.exist?(path) }
    app.set :environment, @settings[0]
    app.set :event_store, @settings[1]
    RubyLLM.config.openai_api_key = @original_key
    TestHelper.reset_network_mocks
  end

  def event(day = "21", name = "Concerto")
    {name: name, start_date: "#{day}/11/2026", location: "Centro Cultural", description: "Concerto com entrada gratuita.", category: "Música", organizer: "Associação Cultural"}
  end

  def stub_openai_analysis(result, status: "completed")
    if result[:events].is_a?(Array)
      candidates = result[:events].map do |item|
        {name: nil, start_date: nil, start_time: nil, end_date: nil, end_time: nil,
         location: nil, description: nil, category: nil, organizer: nil, contact_email: nil,
         contact_tel: nil, price_type: "Desconhecido", event_link1: nil, event_link2: nil,
         event_link3: nil, event_link4: nil, location_evidence: item[:location],
         location_source: "main_text", date_source: "main_text", time_source: "none",
         programme_entry: nil, price_source: "none", review_reason: "none", review_detail: nil}.merge(item)
      end
      result = {panels: [{panel_id: 1, panel_review_reason: "none", panel_review_detail: nil, candidates: candidates}]}
    end
    body = {
      id: "resp_batch", object: "response", status: status, model: "gpt-6.1-terra",
      output: [{id: "msg_batch", type: "message", role: "assistant", content: [{type: "output_text", text: JSON.generate(result)}]}],
      usage: {input_tokens: 200, output_tokens: 150}
    }
    body[:incomplete_details] = {reason: "max_output_tokens"} if status == "incomplete"
    stub_request(:post, "https://api.openai.com/v1/responses").to_return(
      status: 200, headers: {"Content-Type" => "application/json"}, body: JSON.generate(body)
    )
  end

  def submit(events: [event], error: nil, use_image: true, method: :api_bearer, provider: false)
    process = ImageService.method(:validate_and_process)
    analyze = Ocr::SourceWorkflow.method(:call)
    @output, = capture_io do
      ImageService.stub :validate_and_process, ->(upload) {
        path = process.call(upload)
        @paths << path
        path
      } do
        Ocr::SourceWorkflow.stub :call, ->(path, **options) {
          assert File.file?(path), "OCR must receive the original upload"
          raise error if error

          provider ? analyze.call(path, **options) : {events: events, review_items: []}
        } do
          AuthRegistry.stub :authenticate, {authenticated: true, email: "user@example.com", method: method} do
            input = {event_image: Rack::Test::UploadedFile.new(@source, "image/png")}
            input[:use_event_image] = "on" if use_image
            post "/events_ocr", input
          end
        end
      end
    end
    JSON.parse(last_response.body)
  end

  def assert_cleaned
    refute_empty @paths
    @paths.each { |path| refute File.exist?(path), "Processed image leaked: #{path}" }
    assert File.file?(@source), "The source image must not be removed"
  end

  def christmas_flyer
    JSON.parse(File.read(File.join(__dir__, "../fixtures/christmas_flyer_reader.json")), symbolize_names: true)
  end

  def test_christmas_flyer_saves_both_programme_entries_with_a_shared_choir
    stub_openai_analysis(christmas_flyer)

    body = submit(provider: true)

    assert_equal 200, last_response.status, body.fetch("results").map { |result| result.fetch("status") }.inspect
    assert_equal %w[added added], body.fetch("results").map { |result| result.fetch("status") }
    assert_equal [["Missa", "19:00"], ["Concerto de Natal", "20:00"]],
      app.settings.event_store.rows.map { |row| row.values_at(2, 4) }
  end

  def test_reversed_christmas_flyer_saves_both_entries_with_one_image_and_skips_a_repeat
    flyer = christmas_flyer
    candidates = flyer.fetch(:panels).first.fetch(:candidates)
    mass, concert = candidates
    mass[:programme_entry][:line] = "Missa — 19h"
    concert[:programme_entry][:line] = "Concerto de Natal: 20h00"
    candidates.reverse!
    stub_openai_analysis(flyer)

    first = submit(provider: true)
    assert_equal 200, last_response.status
    assert_equal %w[added added], first.fetch("results").map { |result| result.fetch("status") }
    rows = app.settings.event_store.rows.map(&:dup)
    assert_equal [["Concerto de Natal", first.fetch("image_ref")], ["Missa", first.fetch("image_ref")]],
      rows.map { |row| row.values_at(2, 14) }

    retry_body = submit(provider: true)
    assert_equal 200, last_response.status
    assert_equal %w[skipped skipped], retry_body.fetch("results").map { |result| result.fetch("status") }
    assert_equal first.fetch("results").map { |result| result.fetch("range") },
      retry_body.fetch("results").map { |result| result.fetch("existing_row") }
    assert_equal rows, app.settings.event_store.rows
    assert_cleaned
  end

  def test_existing_mass_keeps_its_description_and_only_the_concert_is_added
    flyer = christmas_flyer
    mass = flyer[:panels].first[:candidates].first
    store = app.settings.event_store
    mass_ref = store.seed(mass.merge(description: "Missa celebrada pelo Grupo Coral da Casa do Povo de São Martinho."))
    original_mass = store.rows.first.dup
    stub_openai_analysis(flyer)

    body = submit(provider: true)

    assert_equal 409, last_response.status
    conflict, added = body.fetch("results")
    assert_equal ["conflict", "added"], [conflict.fetch("status"), added.fetch("status")]
    assert_equal [[mass_ref, ["description"]]], conflict.fetch("candidates").map { |candidate| candidate.values_at("reference", "differences") }
    assert_equal ["Concerto de Natal", "20:00"], store.rows.last.values_at(2, 4)
    assert_equal original_mass, store.rows.first
    assert_equal 2, store.rows.size
  end

  def test_christmas_flyer_requires_unique_entries_with_printed_start_times
    [
      ->(candidates) { candidates.first[:time_source] = "banner" },
      ->(candidates) { candidates.first[:programme_entry][:line] = "19h30 — Missa" },
      ->(candidates) { candidates << candidates.first.dup },
      ->(candidates) { candidates << candidates.first.merge(time_source: "banner") },
      ->(candidates) { candidates << candidates.first.merge(end_time: "20:30") },
      ->(candidates) { candidates << candidates.first.merge(category: "Arte") },
      ->(candidates) { candidates << candidates.first.merge(review_reason: "conflicting_main_text") },
      ->(candidates) { candidates << candidates.first.merge(start_time: "19:30") },
      ->(candidates) { candidates << candidates.first.merge(name: "Celebração paroquial", review_reason: "conflicting_main_text") },
      ->(candidates) {
        candidates << candidates.first.merge(name: "Celebração paroquial", review_reason: "conflicting_main_text",
          programme_entry: {line: "19h — Missa", details: nil})
      }
    ].each do |change|
      flyer = christmas_flyer
      mass = flyer[:panels].first[:candidates].first
      store = MemoryEventStore.new
      app.set :event_store, store
      mass_ref = store.seed(mass)
      change.call(flyer[:panels].first[:candidates])
      stub_openai_analysis(flyer)

      body = submit(provider: true)

      assert_equal 409, last_response.status
      concert = body.fetch("results").fetch(1)
      assert_equal "conflict", concert.fetch("status")
      assert_equal [mass_ref], concert.fetch("candidates").map { |candidate| candidate.fetch("reference") }
      assert_equal 1, store.rows.size
    end
  end

  def test_christmas_programme_evidence_leaves_another_candidate_in_review
    flyer = christmas_flyer
    mass = flyer[:panels].first[:candidates].first
    store = app.settings.event_store
    store.seed(mass)
    programme_ref = store.seed(mass.merge(name: "Celebrações da paróquia",
      description: "Liturgia seguida de atuação de três coros."))
    stub_openai_analysis(flyer)

    body = submit(provider: true)

    assert_equal 409, last_response.status
    skipped, conflict = body.fetch("results")
    assert_equal ["skipped", "conflict"], [skipped.fetch("status"), conflict.fetch("status")]
    assert_equal [programme_ref], conflict.fetch("candidates").map { |candidate| candidate.fetch("reference") }
    assert_equal 2, store.rows.size
  end

  def test_a_programme_stored_under_the_mass_title_still_blocks_the_concert
    flyer = christmas_flyer
    mass = flyer[:panels].first[:candidates].first
    store = app.settings.event_store
    programme_ref = store.seed(mass.merge(description: "A celebração começa com a eucaristia, seguida de uma atuação musical de três coros."))
    stub_openai_analysis(flyer)

    body = submit(provider: true)

    assert_equal 409, last_response.status
    assert_equal %w[conflict conflict], body.fetch("results").map { |result| result.fetch("status") }
    assert_equal [programme_ref], body.fetch("results").last.fetch("candidates").map { |candidate| candidate.fetch("reference") }
    assert_equal 1, store.rows.size
  end

  def test_a_matching_ocr_description_of_the_whole_programme_still_blocks_the_concert
    [nil, "20h00", "20:00", "20h"].each do |clock|
      flyer = christmas_flyer
      mass = flyer.fetch(:panels).first.fetch(:candidates).first
      details = "celebrada pelo Grupo Coral da Casa do Povo de São Martinho, seguida de uma atuação musical de três coros"
      details = "#{details} às #{clock}" if clock
      mass[:description] = "Missa #{details}."
      mass[:programme_entry][:details] = details if clock
      store = MemoryEventStore.new
      app.set :event_store, store
      programme_ref = store.seed(mass)
      stub_openai_analysis(flyer)

      body = submit(provider: true)

      assert_equal 409, last_response.status
      assert_equal %w[skipped conflict], body.fetch("results").map { |result| result.fetch("status") }
      assert_equal [programme_ref], body.fetch("results").last.fetch("candidates").map { |candidate| candidate.fetch("reference") }
      assert_equal 1, store.rows.size
    end
  end

  def test_a_programme_opening_time_is_not_a_separate_event_slot
    flyer = christmas_flyer
    programme, item = flyer.fetch(:panels).first.fetch(:candidates)
    programme.merge!(name: "Celebrações da paróquia", programme_entry: nil,
      description: "Abertura do programa às 19h00. A noite inclui uma atuação de três coros.")
    item.merge!(name: "Encontro coral", programme_entry: {line: "20h00 — Encontro coral", details: "Atuação dos coros da ilha às 20h00."},
      description: "Atuação dos coros da ilha às 20h00.")
    store = app.settings.event_store
    original = store.seed(programme)
    stub_openai_analysis(flyer)

    body = submit(provider: true)

    assert_equal 409, last_response.status
    assert_equal %w[skipped conflict], body.fetch("results").map { |result| result.fetch("status") }
    assert_equal [original], body.fetch("results").last.fetch("candidates").map { |candidate| candidate.fetch("reference") }
    assert_equal 1, store.rows.size
  end

  def test_a_quote_that_includes_the_other_printed_slot_cannot_clear_it
    ["20h00 — Concerto de Natal", "Concerto de Natal", "20h00"].each do |other_heading|
      flyer = christmas_flyer
      mass, concert = flyer.fetch(:panels).first.fetch(:candidates)
      mass[:programme_entry][:details] = [mass[:programme_entry][:details], other_heading, concert[:programme_entry][:details]].join("\n")
      mass[:description] = "Missa celebrada pelo Grupo Coral da Casa do Povo de São Martinho e o Coro do Centro Comunitário do Porto Santo."
      store = MemoryEventStore.new
      app.set :event_store, store
      programme_ref = store.seed(mass)
      stub_openai_analysis(flyer)

      body = submit(provider: true)

      assert_equal 409, last_response.status
      assert_equal %w[skipped conflict], body.fetch("results").map { |result| result.fetch("status") }
      assert_equal [programme_ref], body.fetch("results").last.fetch("candidates").map { |candidate| candidate.fetch("reference") }
      assert_equal 1, store.rows.size
    end
  end

  def test_a_line_copied_from_the_other_slots_credits_cannot_clear_it
    flyer = christmas_flyer
    mass, concert = flyer.fetch(:panels).first.fetch(:candidates)
    choir = concert[:programme_entry][:details].lines.last.strip
    mass[:programme_entry][:details] = [mass[:programme_entry][:details], choir].join("\\n")
    mass[:description] = "Missa celebrada pelo Grupo Coral da Casa do Povo de São Martinho e o #{choir}."
    store = app.settings.event_store
    programme_ref = store.seed(mass)
    stub_openai_analysis(flyer)

    body = submit(provider: true)

    assert_equal 409, last_response.status
    assert_equal %w[skipped conflict], body.fetch("results").map { |result| result.fetch("status") }
    assert_equal [programme_ref], body.fetch("results").last.fetch("candidates").map { |candidate| candidate.fetch("reference") }
    assert_equal 1, store.rows.size
  end

  def test_christmas_flyer_time_correction_still_points_to_the_existing_concert
    flyer = christmas_flyer
    concert = flyer[:panels].first[:candidates].last
    store = app.settings.event_store
    concert_ref = store.seed(concert)
    concert[:start_time] = "21:00"
    concert[:programme_entry][:line] = "21h00 — Concerto de Natal"
    stub_openai_analysis(flyer)

    body = submit(provider: true)

    assert_equal 409, last_response.status
    correction = body.fetch("results").last
    assert_equal "conflict", correction.fetch("status")
    assert_equal [[concert_ref, ["start_time"]]], correction.fetch("candidates").map { |candidate| candidate.values_at("reference", "differences") }
    assert_equal ["20:00"], store.rows.map { |row| row.fetch(4) }
  end

  def test_ocr_reads_full_upload_while_publication_image_stays_small
    large_source = Tempfile.new(["ocr_large_source_", ".png"])
    MiniMagick.convert do |convert|
      convert << @source
      convert.resize "1200x1600!"
      convert << large_source.path
    end
    @source = large_source.path
    payload = nil
    publication_size = nil
    request = stub_openai_analysis({events: [event]}).with do |http_request|
      payload = JSON.parse(http_request.body)
      publication_size ||= MiniMagick::Image.new(@paths.last).dimensions
      true
    end
    submit(provider: true)

    assert_equal 200, last_response.status
    attachment = payload.fetch("input").first.fetch("content").find { |part| part["type"] == "input_image" }
    pixels = Base64.decode64(attachment.fetch("image_url").split(",", 2).last)
    assert_equal [1200, 1600], MiniMagick::Image.read(pixels).dimensions
    assert_equal [675, 900], publication_size
    assert_requested request, times: 1
    assert_cleaned
  ensure
    large_source&.close!
  end

  def test_three_provider_503_retries_leave_no_processed_images
    original_retries = RubyLLM.config.max_retries
    RubyLLM.config.max_retries = 1
    request = stub_request(:post, "https://api.openai.com/v1/responses").to_return(
      status: 503, headers: {"Content-Type" => "application/json"},
      body: JSON.generate(error: {code: "server_error", message: "High demand", type: "server_error"})
    )
    3.times do |attempt|
      body = submit(provider: true)

      assert_equal 503, last_response.status
      assert_equal "ocr_temporarily_unavailable", body["error_code"]
      assert_requested request, times: attempt + 1
      assert_cleaned
    end
    assert_equal 3, @paths.uniq.length
    assert_empty app.settings.event_store.rows
  ensure
    RubyLLM.config.max_retries = original_retries
  end

  def test_openai_batch_is_saved_once_and_duplicate_replay_cleans_images
    events = [event, event("22").merge(location: nil, location_source: "none")]
    request = stub_openai_analysis({events: events})

    body = submit(provider: true)
    assert_equal 200, last_response.status
    assert_equal %w[added added], body["results"].map { |result| result["status"] }
    assert_cleaned

    body = submit(provider: true)
    assert_equal 200, last_response.status
    assert_equal "skipped", body["outcome"]
    assert_equal %w[skipped skipped], body["results"].map { |result| result["status"] }
    assert_cleaned
    assert_equal 2, app.settings.event_store.rows.length
    assert_equal "", app.settings.event_store.rows.last[7]
    assert_requested request, times: 2
  end

  def test_reader_review_saves_ready_events_independently
    events = [
      event.merge(location: nil, location_source: "none"),
      event("22", "Segundo concerto"),
      event("23", "Terceiro concerto").merge(end_date: "31/02/2027")
    ]
    request = stub_openai_analysis({events: events})

    body = submit(provider: true)

    assert_equal 200, last_response.status
    assert_equal %w[added added], body.fetch("results").map { |result| result.fetch("status") }
    assert_equal ["Concerto", "Segundo concerto"], body.fetch("events").map { |item| item.fetch("name") }
    refute body.fetch("events").first.key?("location")
    review, = body.fetch("review_items")
    assert_equal 1, body.fetch("review_items").length
    assert_equal "31/02/2027", review.dig("candidate", "end_date")
    assert review.fetch("validation_errors").key?("end_date")
    assert_equal ["Concerto", "Segundo concerto"], app.settings.event_store.rows.map { |row| row[2] }
    assert_requested request, times: 1
    assert_cleaned
  end

  def test_reader_review_without_ready_events_never_writes
    request = stub_openai_analysis({events: [event.merge(start_date: nil, date_source: "none")]})

    app.set :environment, :production
    body = GitHubService.stub :ensure_image, ->(*) { flunk "Held OCR must not publish the image" } do
      submit(provider: true)
    end

    assert_equal 422, last_response.status
    assert_equal "ocr_review_required", body["error_code"]
    assert_empty body.fetch("events")
    assert_equal "missing_start_date", body.fetch("review_items").first.fetch("reason")
    refute body.key?("retry_safe")
    assert_empty app.settings.event_store.rows
    assert_requested request, times: 1
    assert_cleaned
  end

  def test_invalid_or_incomplete_analysis_never_appends_events
    [
      [{events: nil}, "completed"],
      [{events: [event, event("22")]}, "incomplete"],
      [{panels: "invalid"}, "completed"]
    ].each do |result, status|
      request = stub_openai_analysis(result, status: status)

      body = submit(provider: true)

      assert_equal 422, last_response.status
      assert body["message"].start_with?("Erro ao analisar imagem: ")
      assert_equal 1, body["message"].scan("Erro ao analisar imagem:").length
      refute body["retry_safe"]
      assert_empty app.settings.event_store.rows
      assert_cleaned
      assert_requested request, times: 1
      TestHelper.reset_network_mocks
    end
  end

  def test_rate_limit_removes_image_without_changing_retry_contract
    body = submit(error: RubyLLM::RateLimitError.new("Quota exceeded"))

    assert_equal 429, last_response.status
    assert_equal true, body["retry_safe"]
    assert_cleaned
    assert_empty app.settings.event_store.rows
  end

  def test_provider_timeouts_preserve_authentication_policy_and_remove_images
    original_retries = RubyLLM.config.max_retries
    RubyLLM.config.max_retries = 0
    request = stub_request(:post, "https://api.openai.com/v1/responses").to_timeout

    {api_bearer: 503, google_oauth: 422}.each do |method, status|
      submit(provider: true, method: method)

      assert_equal status, last_response.status
      assert_cleaned
    end
    assert_requested request, times: 2
    assert_empty app.settings.event_store.rows
  ensure
    RubyLLM.config.max_retries = original_retries
  end

  def test_unexpected_analysis_failure_removes_image
    submit(error: RuntimeError.new("Invalid model output"))

    assert_equal 422, last_response.status
    assert_cleaned
  end

  def test_invalid_analysis_result_removes_image
    submit(events: {unexpected: "object"})

    assert_equal 422, last_response.status
    assert_cleaned
  end

  def test_empty_analysis_removes_unused_image
    submit(events: [])

    assert_equal 200, last_response.status
    assert_cleaned
    assert_empty app.settings.event_store.rows
  end

  def test_conflicts_without_flyer_remove_image
    submit
    body = submit(events: [event("21", "Outro título")], use_image: false)

    assert_equal 409, last_response.status
    refute body.key?("image_ref")
    assert_cleaned
  end

  def test_partial_failure_without_flyer_removes_image
    app.settings.event_store.append_failure_after = 1
    request = stub_openai_analysis({events: [
      event, event("22"), event("23"),
      event("24", "Concerto para rever").merge(end_date: "31/02/2027")
    ]})
    body = submit(provider: true, use_image: false)

    assert_equal 503, last_response.status
    assert_equal "ingestion_failed", body["error_code"]
    assert_equal %w[added failed not_attempted], body["results"].map { |result| result["status"] }
    assert_equal 1, app.settings.event_store.rows.length
    assert_equal "Concerto para rever", body.fetch("review_items").first.dig("candidate", "name")
    refute body.key?("retry_safe")
    refute body.key?("image_ref")
    assert_requested request, times: 1
    assert_cleaned
  end

  def test_uncertain_append_retains_image_and_does_not_advertise_safe_retry
    append = app.settings.event_store.method(:append)
    body = nil
    app.settings.event_store.stub :append, ->(*args) {
      append.call(*args)
      raise "Lost append response"
    } do
      body = submit(events: [event, event("22")])
    end

    assert_equal 503, last_response.status
    assert_equal "ingestion_failed", body["error_code"]
    refute body["retry_safe"]
    assert_equal 1, app.settings.event_store.rows.length
    assert_equal File.basename(@paths.last, ".webp"), body["image_ref"]
    assert File.file?(@paths.last), "An uncertain write must preserve the review image"
  end

  def test_failed_retry_does_not_remove_another_requests_review_image
    submit
    submit(events: [event("21", "Outro título")])
    assert_equal 409, last_response.status
    review_path = @paths.last
    assert File.file?(review_path)

    submit(error: RubyLLM::ServiceUnavailableError.new("Unavailable"))

    assert_equal 503, last_response.status
    refute File.exist?(@paths.last)
    assert File.file?(review_path), "Cleanup must affect only the current request's image"
  end

  def test_already_removed_image_does_not_change_the_ingestion_result
    append = app.settings.event_store.method(:append)
    app.settings.event_store.stub :append, ->(*args) {
      File.unlink(@paths.last)
      append.call(*args)
    } do
      submit(use_image: false)
    end

    assert_equal 200, last_response.status
    assert_cleaned
    assert_equal 1, app.settings.event_store.rows.length
    refute_includes @output, "Failed to remove processed image"
  end

  def test_cleanup_failure_is_logged_without_turning_a_saved_batch_into_a_retryable_error
    File.stub :unlink, ->(*) { raise Errno::EACCES, "cleanup denied" } do
      submit
    end

    assert_equal 200, last_response.status
    assert_equal 1, app.settings.event_store.rows.length
    assert File.file?(@paths.last)
    assert_includes @output, "cleanup denied"
  end
end
