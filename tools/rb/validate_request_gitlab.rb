#!/usr/bin/env ruby
# frozen_string_literal: true

# GitLab counterpart of validate_request.rb. Checks a publication request before
# anything is downloaded and writes the accepted values, as shell assignments, to the
# file given as argument. The request comes from another project, so it is untrusted;
# the facts are read from the public GitLab API.

require "json"
require_relative "package_tools"
require_relative "publishers"

REPOSITORY = %r{\A[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}\z}
PIPELINE_ID = /\A[0-9]{1,20}\z/
VERSION_TAG = /\Av[0-9][A-Za-z0-9._+]{0,60}\z/
# Job of ci/gitlab/arch-package.yml that keeps the package as its artifact.
PACKAGE_JOB = "package"

def reject(message)
  PackageTools.abort_with "Publication rejected: #{message}"
end

def api(path)
  url = "#{ENV.fetch("CI_API_V4_URL")}/projects/#{path}"
  JSON.parse(PackageTools.capture!("curl", "--silent", "--show-error", "--fail", url))
end

# Returns the version tag and the id of the job that built the package.
def verify_pipeline(repository, pipeline_id)
  project = repository.sub("/", "%2F")
  details = api(project)
  reject "project is not #{repository}" unless details["path_with_namespace"] == repository
  reject "#{repository} is a fork" if details["forked_from_project"]

  pipeline = api("#{project}/pipelines/#{pipeline_id}")
  tag = pipeline["ref"].to_s
  reject "pipeline does not belong to #{repository}" unless pipeline["project_id"] == details["id"]
  reject "#{pipeline["source"]} pipelines cannot publish" unless %w[push web].include?(pipeline["source"])
  reject "pipeline was not started by a version tag" unless pipeline["tag"] && tag.match?(VERSION_TAG)

  commit = api("#{project}/repository/tags/#{tag}").dig("commit", "id")
  reject "tag #{tag} does not point to the built commit" unless commit && commit == pipeline["sha"]

  jobs = api("#{project}/pipelines/#{pipeline_id}/jobs?per_page=100")
  failed = jobs.select { |job| %w[failed canceled].include?(job["status"]) && !job["allow_failure"] }
  reject "pipeline has failed or cancelled jobs" unless failed.empty?
  package = jobs.find { |job| job["name"] == PACKAGE_JOB && job["status"] == "success" }
  reject "pipeline has no successful #{PACKAGE_JOB} job" unless package

  [tag, Integer(package["id"])]
end

output = ARGV.fetch(0) { PackageTools.abort_with "usage: validate_request_gitlab.rb OUTPUT" }
repository = ENV.fetch("REQUEST_SOURCE_REPOSITORY", "")
pipeline_id = ENV.fetch("REQUEST_PIPELINE_ID", "")

if repository.empty? && pipeline_id.empty?
  reject "a triggered pipeline needs a project" if ENV["CI_PIPELINE_SOURCE"] == "pipeline"
  values = { "MODE" => "rebuild", "PACKAGE_TYPE" => "", "TARGETS" => "deb rpm arch" }
else
  reject "invalid source_repository" unless repository.match?(REPOSITORY)
  reject "invalid pipeline_id" unless pipeline_id.match?(PIPELINE_ID)
  publisher = Publishers.find(repository)
  reject "#{repository} is not an authorized publisher" unless publisher
  reject "#{repository} cannot publish arch packages" unless publisher.fetch("types").include?("arch")

  tag, job_id = verify_pipeline(repository, pipeline_id)
  values = { "MODE" => "pipeline", "PACKAGE_TYPE" => "arch", "TARGETS" => "arch", "TAG" => tag, "JOB_ID" => job_id }
end

File.write(output, values.map { |name, value| "REQUEST_#{name}='#{value}'\n" }.join)
PackageTools.info "Request accepted (#{values["MODE"]})"
