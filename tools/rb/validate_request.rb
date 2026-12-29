#!/usr/bin/env ruby
# frozen_string_literal: true

# Validates a publication request before anything is downloaded. The request comes
# from `repository_dispatch` or `workflow_dispatch`, so every field is untrusted.

require "json"
require_relative "package_tools"
require_relative "publishers"

FORMATS = {
  "package_type" => /\A(deb|rpm|arch)\z/,
  "source_repository" => %r{\A[A-Za-z0-9_.-]{1,39}/[A-Za-z0-9_.-]{1,100}\z},
  "tag" => /\Av?[0-9][A-Za-z0-9._+-]{0,60}\z/,
  "run_id" => /\A[0-9]{1,20}\z/,
  "artifact_pattern" => /\A[A-Za-z0-9._*+-]{1,120}\z/
}.freeze

ARCH_WORKFLOW = ".github/workflows/release.yml"
RELEASE_BRANCH = "main"

def reject(message)
  PackageTools.abort_with "Publication rejected: #{message}"
end

def api(path)
  JSON.parse(PackageTools.capture!("gh", "api", path))
end

def verify_run(repository, run_id, package_type, publisher)
  run = api("repos/#{repository}/actions/runs/#{run_id}")
  reject "run does not belong to #{repository}" unless run.dig("repository", "full_name") == repository
  reject "run was built from a fork" unless run.dig("head_repository", "full_name") == repository
  reject "pull request runs cannot publish" if run["event"].to_s.start_with?("pull_request")

  jobs = api("repos/#{repository}/actions/runs/#{run_id}/jobs?per_page=100").fetch("jobs")
  conclusions = jobs.map { |job| job["conclusion"] }.compact
  reject "run has failed or cancelled jobs" unless (conclusions - %w[success skipped]).empty?
  reject "run has no successful job" unless conclusions.include?("success")

  verify_arch_run(repository, run, publisher) if package_type == "arch"
end

# Arch packages must come from the release workflow, running on a version tag, on the
# release branch of the publisher or, when started by hand, on RELEASE_BRANCH.
def verify_arch_run(repository, run, publisher)
  reject "Arch packages must come from #{ARCH_WORKFLOW}" unless run["path"].to_s.split("@").first == ARCH_WORKFLOW

  ref = run["head_branch"].to_s
  case run["event"]
  when "push"
    return if ref == publisher["release_branch"]

    reject "run was not started by a version tag" unless ref.match?(/\Av[0-9][A-Za-z0-9._+-]*\z/)
    commit = api("repos/#{repository}/commits/refs/tags/#{ref}")
    reject "tag #{ref} does not point to the built commit" unless commit["sha"] == run["head_sha"]
  when "workflow_dispatch"
    reject "manual releases must run on #{RELEASE_BRANCH}" unless ref == RELEASE_BRANCH
  else
    reject "event #{run["event"]} cannot publish Arch packages"
  end
end

def verify_release(repository, tag)
  release = api("repos/#{repository}/releases/tags/#{tag}")
  reject "release #{tag} is a draft" if release["draft"]
end

request = FORMATS.keys.to_h { |name| [name, ENV.fetch("REQUEST_#{name.upcase}", "")] }

request.each do |name, value|
  reject "invalid #{name}" unless value.empty? || value.match?(FORMATS.fetch(name))
end

if request.values.all?(&:empty?)
  reject "a dispatch needs package_type and source_repository" if ENV["EVENT_NAME"] == "repository_dispatch"
  mode = "rebuild"
else
  type = request.fetch("package_type")
  repository = request.fetch("source_repository")
  reject "package_type and source_repository are required" if type.empty? || repository.empty?

  publisher = Publishers.find(repository)
  reject "#{repository} is not an authorized publisher" unless publisher
  reject "#{repository} cannot publish #{type} packages" unless publisher.fetch("types").include?(type)

  if !request.fetch("run_id").empty?
    mode = "run"
    verify_run(repository, request.fetch("run_id"), type, publisher)
  elsif !request.fetch("tag").empty?
    mode = "release"
    verify_release(repository, request.fetch("tag"))
  else
    reject "run_id or tag is required"
  end
end

request["artifact_pattern"] = "*" if request["artifact_pattern"].empty?
outputs = request.merge("mode" => mode, "targets" => request["package_type"] == "arch" ? "arch" : "deb rpm")
outputs["targets"] = "deb rpm arch" if mode == "rebuild"

lines = outputs.map { |name, value| "#{name}=#{value}\n" }.join
ENV["GITHUB_OUTPUT"] ? File.write(ENV["GITHUB_OUTPUT"], lines, mode: "a") : print(lines)
PackageTools.info "Request accepted (#{mode})"
