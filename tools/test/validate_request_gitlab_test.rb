#!/usr/bin/env ruby
# frozen_string_literal: true

# Tests the checks of a GitLab publication request. `curl` is replaced by a stub that
# serves canned API responses, so nothing leaves the machine.

require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"

class ValidateRequestGitlabTest < Minitest::Test
  SCRIPT = File.expand_path("../rb/validate_request_gitlab.rb", __dir__)
  REPOSITORY = "argvus/argvus"

  def setup
    @dir = Dir.mktmpdir("validate-request-gitlab-test")
    stub = <<~SH
      #!/bin/sh
      for url; do :; done
      file="#{@dir}/$(printf '%s' "${url#https://gitlab.test/projects/}" | tr '/?=&%' '_____').json"
      [ -f "$file" ] && cat "$file" || { echo "HTTP 404" >&2; exit 22; }
    SH
    File.write(File.join(@dir, "curl"), stub, perm: 0o755)
    @project = { "id" => 7, "path_with_namespace" => REPOSITORY }
    @pipeline = { "project_id" => 7, "source" => "push", "tag" => true, "ref" => "v0.1.0", "sha" => "abc" }
    @jobs = [{ "id" => 42, "name" => "package", "status" => "success" },
             { "id" => 43, "name" => "publish", "status" => "running" }]
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def serve(path, body)
    File.write(File.join(@dir, "#{path.tr("/?=&%", "_")}.json"), JSON.generate(body))
  end

  def validate(repository: REPOSITORY, pipeline_id: "1", source: "pipeline")
    serve("argvus%2Fargvus", @project)
    serve("argvus%2Fargvus/pipelines/1", @pipeline)
    serve("argvus%2Fargvus/pipelines/1/jobs?per_page=100", @jobs)
    serve("argvus%2Fargvus/repository/tags/v0.1.0", { "commit" => { "id" => "abc" } })
    env = { "PATH" => "#{@dir}:#{ENV.fetch("PATH")}", "CI_API_V4_URL" => "https://gitlab.test",
            "CI_PIPELINE_SOURCE" => source, "REQUEST_SOURCE_REPOSITORY" => repository,
            "REQUEST_PIPELINE_ID" => pipeline_id }
    result = File.join(@dir, "request.env")
    output, status = Open3.capture2e(env, "ruby", SCRIPT, result)
    [status.success? ? File.read(result) : output, status.success?]
  end

  def assert_rejected(reason, result)
    output, ok = result
    refute ok, output
    assert_includes output, reason
  end

  def test_accepts_a_release_pipeline
    output, ok = validate
    assert ok, output
    assert_includes output, "REQUEST_MODE='pipeline'"
    assert_includes output, "REQUEST_TARGETS='arch'"
    assert_includes output, "REQUEST_TAG='v0.1.0'"
    assert_includes output, "REQUEST_JOB_ID='42'"
  end

  def test_only_a_person_starts_a_rebuild
    output, ok = validate(repository: "", pipeline_id: "", source: "web")
    assert ok, output
    assert_includes output, "REQUEST_TARGETS='deb rpm arch'"
    assert_rejected "needs a project", validate(repository: "", pipeline_id: "")
  end

  def test_rejects_malformed_fields
    assert_rejected "invalid source_repository", validate(repository: "argvus/argvus; id")
    assert_rejected "invalid source_repository", validate(repository: "argvus/argvus\nx")
    assert_rejected "invalid source_repository", validate(repository: "")
    assert_rejected "invalid pipeline_id", validate(pipeline_id: "1 && id")
    assert_rejected "invalid pipeline_id", validate(pipeline_id: "")
  end

  def test_rejects_unknown_publishers_and_types
    assert_rejected "not an authorized publisher", validate(repository: "evil/argvus")
    assert_rejected "cannot publish arch", validate(repository: "orbitbits/tildr-deb")
  end

  def test_rejects_forks_and_foreign_pipelines
    @project["forked_from_project"] = { "id" => 1 }
    assert_rejected "is a fork", validate
    @project.delete("forked_from_project")
    @pipeline["project_id"] = 8
    assert_rejected "does not belong", validate
  end

  def test_rejects_other_pipelines
    @pipeline["source"] = "merge_request_event"
    assert_rejected "merge_request_event pipelines cannot publish", validate
    @pipeline["source"] = "push"
    @pipeline["tag"] = false
    assert_rejected "version tag", validate
    @pipeline.merge!("tag" => true, "ref" => "v1'; id; '")
    assert_rejected "version tag", validate
  end

  def test_rejects_a_moved_tag
    @pipeline["sha"] = "def"
    assert_rejected "does not point", validate
  end

  def test_rejects_failed_or_missing_builds
    @jobs << { "id" => 44, "name" => "release", "status" => "failed" }
    assert_rejected "failed or cancelled", validate
    @jobs.last["allow_failure"] = true
    output, ok = validate
    assert ok, output
    @jobs = [{ "id" => 42, "name" => "package", "status" => "running" }]
    assert_rejected "no successful package job", validate
  end
end
