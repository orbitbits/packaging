#!/usr/bin/env ruby
# frozen_string_literal: true

# Tests the publication request checks. `gh` is replaced by a stub that serves
# canned API responses, so nothing leaves the machine.

require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"

class ValidateRequestTest < Minitest::Test
  SCRIPT = File.expand_path("../rb/validate_request.rb", __dir__)
  REPOSITORY = "argvus/argvus"

  def setup
    @dir = Dir.mktmpdir("validate-request-test")
    stub = <<~SH
      #!/bin/sh
      file="#{@dir}/$(printf '%s' "$2" | tr '/?=&' '____').json"
      [ -f "$file" ] && cat "$file" || { echo "HTTP 404" >&2; exit 1; }
    SH
    File.write(File.join(@dir, "gh"), stub, perm: 0o755)
    @run = { "repository" => { "full_name" => REPOSITORY }, "head_repository" => { "full_name" => REPOSITORY },
             "event" => "push", "head_branch" => "v0.1.0", "head_sha" => "abc",
             "path" => ".github/workflows/release.yml" }
    @jobs = [{ "conclusion" => "success" }, { "conclusion" => nil }]
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def serve(path, body)
    File.write(File.join(@dir, "#{path.tr("/?=&", "____")}.json"), JSON.generate(body))
  end

  def validate(event: "repository_dispatch", **fields)
    serve("repos/#{REPOSITORY}/actions/runs/1", @run)
    serve("repos/#{REPOSITORY}/actions/runs/1/jobs?per_page=100", { "jobs" => @jobs })
    serve("repos/#{REPOSITORY}/commits/refs/tags/v0.1.0", { "sha" => "abc" })
    env = { "PATH" => "#{@dir}:#{ENV.fetch("PATH")}", "EVENT_NAME" => event, "GITHUB_OUTPUT" => nil }
    %w[package_type source_repository tag run_id artifact_pattern].each do |name|
      env["REQUEST_#{name.upcase}"] = fields.fetch(name.to_sym, "")
    end
    output, status = Open3.capture2e(env, "ruby", SCRIPT)
    [output, status.success?]
  end

  def arch_request(**overrides)
    validate(package_type: "arch", source_repository: REPOSITORY, run_id: "1", artifact_pattern: "argvus-*", **overrides)
  end

  def assert_rejected(reason, result)
    output, ok = result
    refute ok, output
    assert_includes output, reason
  end

  def test_accepts_a_release_run
    output, ok = arch_request
    assert ok, output
    assert_includes output, "mode=run"
    assert_includes output, "targets=arch"
  end

  def test_rebuild_has_every_target_but_dispatch_needs_fields
    output, ok = validate(event: "push")
    assert ok, output
    assert_includes output, "targets=deb rpm arch"
    assert_rejected "a dispatch needs", validate
  end

  def test_rejects_shell_metacharacters_and_traversal
    assert_rejected "invalid source_repository", arch_request(source_repository: "argvus/argvus; id")
    assert_rejected "invalid run_id", arch_request(run_id: "1 && curl x")
    assert_rejected "invalid artifact_pattern", arch_request(artifact_pattern: "$(id)")
    assert_rejected "invalid artifact_pattern", arch_request(artifact_pattern: "../x")
    assert_rejected "invalid package_type", arch_request(package_type: "arch\nmode=rebuild")
    assert_rejected "invalid tag", arch_request(tag: "v1\ntargets=deb")
  end

  def test_rejects_unknown_publisher_and_wrong_type
    assert_rejected "not an authorized publisher", arch_request(source_repository: "evil/argvus")
    assert_rejected "cannot publish deb", arch_request(package_type: "deb")
  end

  def test_rejects_forks_pull_requests_and_failed_runs
    @run["head_repository"] = { "full_name" => "evil/argvus" }
    assert_rejected "fork", arch_request
    @run["head_repository"] = { "full_name" => REPOSITORY }

    @run["event"] = "pull_request"
    assert_rejected "pull request", arch_request
    @run["event"] = "push"

    @jobs = [{ "conclusion" => "failure" }]
    assert_rejected "failed or cancelled", arch_request
  end

  def test_rejects_other_workflows_branches_and_events
    @run["path"] = ".github/workflows/ci.yml"
    assert_rejected "must come from", arch_request
    @run["path"] = ".github/workflows/release.yml"

    @run["head_branch"] = "main"
    assert_rejected "version tag", arch_request

    @run["event"] = "workflow_dispatch"
    output, ok = arch_request
    assert ok, output

    @run["head_branch"] = "feature"
    assert_rejected "manual releases", arch_request

    @run["event"] = "schedule"
    assert_rejected "cannot publish", arch_request
  end

  def test_rejects_moved_tag
    @run["head_sha"] = "def"
    assert_rejected "does not point", arch_request
  end

  def test_existing_deb_publisher_still_works
    run = @run.merge("repository" => { "full_name" => "orbitbits/tildr-deb" },
                     "head_repository" => { "full_name" => "orbitbits/tildr-deb" },
                     "head_branch" => "main", "path" => ".github/workflows/build-deb.yml")
    serve("repos/orbitbits/tildr-deb/actions/runs/7", run)
    serve("repos/orbitbits/tildr-deb/actions/runs/7/jobs?per_page=100", { "jobs" => @jobs })
    output, ok = validate(package_type: "deb", source_repository: "orbitbits/tildr-deb", run_id: "7",
                          artifact_pattern: "tildr-deb-*")
    assert ok, output
    assert_includes output, "targets=deb rpm"
  end

  # Smog and Tildr build every format in their own release workflow, which starts on a
  # push to main.
  def test_products_publish_every_format_from_main
    %w[smog tildr].each do |product|
      %w[deb rpm arch].each do |type|
        output, ok = product_request(product, type)
        assert ok, output
      end
    end
  end

  def test_products_publish_arch_only_from_their_release
    assert_rejected "version tag", product_request("smog", "arch", "head_branch" => "feature")
    assert_rejected "must come from", product_request("smog", "arch", "path" => ".github/workflows/ci.yml")
  end

  def product_request(product, type, run = {})
    repository = "orbitbits/#{product}"
    serve("repos/#{repository}/actions/runs/7",
          @run.merge("repository" => { "full_name" => repository },
                     "head_repository" => { "full_name" => repository },
                     "head_branch" => "main").merge(run))
    serve("repos/#{repository}/actions/runs/7/jobs?per_page=100", { "jobs" => @jobs })
    validate(package_type: type, source_repository: repository, run_id: "7",
             artifact_pattern: "#{product}-#{type}")
  end
end
