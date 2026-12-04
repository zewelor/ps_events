require "fileutils"
require "open3"
require "psych"
require "shellwords"
require "tmpdir"
require "minitest/autorun"

class DockerChecksRoutingTest < Minitest::Test
  SCRIPT = File.expand_path("../.github/scripts/docker_checks_tests_required.sh", __dir__)
  CONTEXT_EXPORT = File.expand_path("../.github/scripts/export_docker_context.sh", __dir__)
  DOCKERIGNORE = File.expand_path("../.dockerignore", __dir__)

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

  def test_workflow_changes_run_tests
    assert tests_required(".github/workflows/docker_checks.yml")
    assert tests_required(".github/workflows/jekyll_site.yml")
    assert tests_required(".github/workflows/regenerate_events.yml")
  end

  def test_docs_only_push_with_special_filenames_skips_tests
    outputs = detect_outputs(["docs/café.md", "docs/line\nbreak.md"])
    assert_equal(
      {"docker_lint" => "false", "tests" => "false", "image" => "false"},
      outputs
    )
  end

  def test_ruby_test_only_changes_run_tests_and_skip_images
    assert_equal(
      {"docker_lint" => "false", "tests" => "true", "image" => "false"},
      detect_outputs(["test/server/health_endpoint_test.rb"])
    )
  end

  def test_compose_changes_run_lint_and_tests_but_skip_images
    assert_equal(
      {"docker_lint" => "true", "tests" => "true", "image" => "false"},
      detect_outputs(["docker-compose.ci.yml"])
    )
  end

  def test_new_runtime_path_selects_images
    assert_equal(
      {"docker_lint" => "false", "tests" => "true", "image" => "true"},
      detect_outputs(["config/puma.rb"], included: ["config/puma.rb"])
    )
  end

  def test_dockerignore_changes_enable_all_checks
    [".dockerignore", "Dockerfile.dockerignore"].each do |path|
      assert_equal(
        {"docker_lint" => "true", "tests" => "true", "image" => "true"},
        detect_outputs([path]),
        path
      )
    end
  end

  def test_workflow_dispatch_and_missing_base_sha_enable_all_checks
    expected = {"docker_lint" => "true", "tests" => "true", "image" => "true"}

    assert_equal expected, detect_outputs(["docs/lessons.md"], event_name: "workflow_dispatch")
    assert_equal expected, detect_outputs(["docs/lessons.md"], base_sha: "0" * 40)
  end

  def test_empty_diff_runs_backend_verification_and_selects_images
    assert_equal(
      {"docker_lint" => "false", "tests" => "true", "image" => "true"},
      detect_outputs([])
    )
  end

  def test_existing_dockerfile_ignore_can_reinclude_site_files
    assert_equal(
      {"docker_lint" => "false", "tests" => "true", "image" => "true"},
      detect_outputs(["events_listing/about_us.md"], included: ["events_listing/about_us.md"], dockerfile_ignore: true)
    )
  end

  def test_primary_dockerignore_can_reinclude_site_files
    assert_equal(
      {"docker_lint" => "false", "tests" => "true", "image" => "true"},
      detect_outputs(["events_listing/about_us.md"], included: ["events_listing/about_us.md"], dockerignore: ".*\n")
    )
  end

  def test_rename_from_runtime_source_into_docs_runs_tests_and_selects_production_image
    Dir.mktmpdir do |directory|
      git!(directory, "init", "-q")
      git!(directory, "config", "user.name", "Routing Test")
      git!(directory, "config", "user.email", "routing@example.invalid")

      source_path = File.join(directory, "lib/server/old_helper.rb")
      FileUtils.mkdir_p(File.dirname(source_path))
      File.write(source_path, "source\n")
      FileUtils.cp(DOCKERIGNORE, directory)
      git!(directory, "add", "-f", "--", ".dockerignore", "lib/server/old_helper.rb")
      git!(directory, "commit", "-qm", "add runtime source")
      base_sha = git!(directory, "rev-parse", "HEAD").strip

      destination_path = File.join(directory, "docs/old_helper.md")
      FileUtils.mkdir_p(File.dirname(destination_path))
      FileUtils.mv(source_path, destination_path)
      git!(directory, "add", "-f", "-A", "--", "lib/server/old_helper.rb", "docs/old_helper.md")
      git!(directory, "commit", "-qm", "move runtime source into docs")

      outputs = run_detect_step(directory, base_sha: base_sha, included: ["lib/server/old_helper.rb"])
      assert_equal(
        {"docker_lint" => "false", "tests" => "true", "image" => "true"},
        outputs
      )
    end
  end

  private

  def detect_outputs(paths, event_name: "push", base_sha: nil, included: [], dockerfile_ignore: false, dockerignore: nil)
    Dir.mktmpdir do |directory|
      git!(directory, "init", "-q")
      git!(directory, "config", "user.name", "Routing Test")
      git!(directory, "config", "user.email", "routing@example.invalid")
      git!(directory, "config", "core.quotePath", "true")
      File.write(File.join(directory, ".dockerignore"), dockerignore || File.read(DOCKERIGNORE))
      git!(directory, "add", "-f", "--", ".dockerignore")
      if dockerfile_ignore
        File.write(File.join(directory, "Dockerfile.dockerignore"), ".git\n")
        git!(directory, "add", "-f", "--", "Dockerfile.dockerignore")
      end
      git!(directory, "commit", "-qm", "Base")
      initial_sha = git!(directory, "rev-parse", "HEAD").strip

      paths.each do |path|
        full_path = File.join(directory, path)
        FileUtils.mkdir_p(File.dirname(full_path))
        File.write(full_path, "\n")
      end
      git!(directory, "add", "-f", "--", *paths) unless paths.empty?
      git!(directory, "commit", "--allow-empty", "-qm", "Test change")

      run_detect_step(directory, event_name: event_name, base_sha: base_sha || initial_sha, included: included)
    end
  end

  def run_detect_step(directory, base_sha:, included:, event_name: "push")
    workflow = Psych.safe_load_file(File.expand_path("../.github/workflows/docker_checks.yml", __dir__), aliases: true)
    selection = workflow.fetch("jobs").fetch("changes").fetch("steps").find { |step| step["id"] == "detect" }.fetch("run")

    destination = File.join(directory, "outputs")
    env = {"GITHUB_EVENT_NAME" => event_name, "BASE_SHA" => base_sha, "GITHUB_SHA" => "HEAD", "GITHUB_OUTPUT" => destination}
    script_dir = File.join(directory, ".github/scripts")
    FileUtils.mkdir_p(script_dir)
    FileUtils.cp(SCRIPT, script_dir)
    install_context_exporter(script_dir, included)
    output, status = Open3.capture2e(env, "bash", "-c", selection, chdir: directory)
    assert status.success?, output
    File.readlines(destination, chomp: true).to_h { |line| line.split("=", 2) }
  end

  def tests_required(*paths)
    output, status = Open3.capture2("bash", SCRIPT, stdin_data: paths.map { |path| "#{path}\0" }.join)
    assert status.success?, "routing helper failed: #{output}"
    output.strip == "true"
  end

  def install_context_exporter(script_dir, included)
    if ENV["TEST_REAL_DOCKER_CONTEXT"] == "1"
      FileUtils.cp(CONTEXT_EXPORT, script_dir)
      return
    end

    File.write(File.join(script_dir, File.basename(CONTEXT_EXPORT)), <<~BASH)
      set -euo pipefail
      destination="${2#type=local,dest=}"
      mkdir -p "$destination"
      for path in #{Shellwords.join(included)}; do
        if [[ -e "$1/$path" ]]; then
          mkdir -p "$destination/$(dirname "$path")"
          touch "$destination/$path"
        fi
      done
    BASH
  end

  def git!(directory, *arguments)
    output, status = Open3.capture2e("git", *arguments, chdir: directory)
    assert status.success?, "git #{arguments.join(" ")} failed: #{output}"
    output
  end
end
