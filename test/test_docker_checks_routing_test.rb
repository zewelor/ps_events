require "fileutils"
require "open3"
require "psych"
require "tmpdir"
require "minitest/autorun"

class DockerChecksRoutingTest < Minitest::Test
  SCRIPT = File.expand_path("../.github/scripts/docker_checks_tests_required.sh", __dir__)

  def test_documentation_only_changes_skip_tests
    refute tests_required("AGENTS.md", "README.md", "README.adoc", "docs/lessons.md")
  end

  def test_frontend_and_administration_only_changes_skip_tests
    paths = [
      ".github/renovate.json5",
      "events.csv",
      "events_listing/about_us.md",
      "events_listing/assets/images/event.webp",
      "e2e/add_event_prefill.spec.js",
      "test/ocr_review_test.js",
      ".github/workflows/frontend_checks.yml",
      ".github/workflows/README.md"
    ]

    paths.each do |path|
      refute tests_required(path), path
    end
  end

  def test_mixed_frontend_and_backend_changes_run_tests
    assert tests_required("events_listing/about_us.md", ".github/renovate.json5", "lib/server/event_validation.rb")
  end

  def test_root_images_remain_backend_inputs
    assert tests_required("images/event.webp")
  end

  def test_shared_frontend_inputs_run_backend_tests
    assert tests_required("lib/event_schema.json")
    assert tests_required("test/fixtures/ocr/images/pijama_2026_facebook_poster.jpg")
    assert tests_required("test/server/something_test.js")
  end

  def test_markdown_outside_documentation_paths_runs_tests
    assert tests_required("lib/templates/email.md")
    assert tests_required("bin/runtime-help.md")
    assert tests_required(".agents/skills/README.md")
  end

  def test_workflow_changes_and_empty_change_sets_run_tests
    assert tests_required(".github/workflows/docker_checks.yml")
    assert tests_required(".github/workflows/jekyll_site.yml")
    assert tests_required(".github/workflows/regenerate_events.yml")
    assert tests_required
  end

  def test_pr_rename_from_runtime_source_into_docs_keeps_tests_enabled
    Dir.mktmpdir do |directory|
      git!(directory, "init", "-q")
      git!(directory, "config", "user.name", "Routing Test")
      git!(directory, "config", "user.email", "routing@example.invalid")

      source_path = File.join(directory, "lib/server/event.rb")
      FileUtils.mkdir_p(File.dirname(source_path))
      File.write(source_path, "source content\n")
      git!(directory, "add", ".")
      git!(directory, "commit", "-qm", "add runtime source")
      base_sha = git_output!(directory, "rev-parse", "HEAD").strip

      destination_path = File.join(directory, "docs/event.md")
      FileUtils.mkdir_p(File.dirname(destination_path))
      FileUtils.mv(source_path, destination_path)
      git!(directory, "add", "-A")
      git!(directory, "commit", "-qm", "move runtime source into docs")

      changed_paths = git_output!(directory, "diff", "--name-only", "--no-renames", "-z", base_sha, "HEAD", "--").split("\0").sort
      assert_equal ["docs/event.md", "lib/server/event.rb"], changed_paths
      assert tests_required(*changed_paths)
    end
  end

  def test_docs_only_push_with_special_filenames_skips_tests
    workflow = Psych.safe_load_file(File.expand_path("../.github/workflows/docker_checks.yml", __dir__), aliases: true)
    selection = workflow.fetch("jobs").fetch("changes").fetch("steps").find { |step| step["id"] == "detect" }.fetch("run")

    Dir.mktmpdir do |directory|
      git!(directory, "init", "-q")
      git!(directory, "config", "user.name", "Routing Test")
      git!(directory, "config", "user.email", "routing@example.invalid")
      git!(directory, "config", "core.quotePath", "true")
      git!(directory, "commit", "--allow-empty", "-qm", "Empty base")
      base_sha = git_output!(directory, "rev-parse", "HEAD").strip
      FileUtils.mkdir_p(File.join(directory, "docs"))
      File.write(File.join(directory, "docs/café.md"), "\n")
      File.write(File.join(directory, "docs/line\nbreak.md"), "\n")
      git!(directory, "add", "--", "docs/")
      git!(directory, "commit", "-qm", "Documentation only")

      destination = File.join(directory, "outputs")
      env = {"GITHUB_EVENT_NAME" => "push", "BASE_SHA" => base_sha, "GITHUB_SHA" => "HEAD", "GITHUB_OUTPUT" => destination}
      script_dir = File.join(directory, ".github/scripts")
      FileUtils.mkdir_p(script_dir)
      FileUtils.cp(SCRIPT, script_dir)
      output, status = Open3.capture2e(env, "bash", "-c", selection, chdir: directory)
      assert status.success?, output
      assert_equal ["docker_lint=false", "tests=false"], File.readlines(destination, chomp: true)
    end
  end

  private

  def tests_required(*paths)
    output, status = Open3.capture2("bash", SCRIPT, stdin_data: paths.map { |path| "#{path}\0" }.join)
    assert status.success?, "routing helper failed: #{output}"
    output.strip == "true"
  end

  def git!(directory, *arguments)
    output, status = Open3.capture2("git", *arguments, chdir: directory)
    assert status.success?, "git #{arguments.join(" ")} failed: #{output}"
  end

  def git_output!(directory, *arguments)
    output, status = Open3.capture2("git", *arguments, chdir: directory)
    assert status.success?, "git #{arguments.join(" ")} failed: #{output}"
    output
  end
end
