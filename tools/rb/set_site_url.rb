#!/usr/bin/env ruby
# frozen_string_literal: true

# Points the site at another address. The sources name the GitHub Pages domain; the
# GitLab pipeline serves the same site from its own address.

require_relative "package_tools"

DEFAULT_URL = "https://packages.orbitbits.com"
FILES = %w[_config.yml _data/generic.yml].freeze

url = ARGV.fetch(0) { PackageTools.abort_with "usage: set_site_url.rb URL" }
PackageTools.abort_with "Invalid site URL: #{url}" unless url.match?(%r{\Ahttps://[a-z0-9.-]+\z})

FILES.each do |file|
  content = File.read(file)
  PackageTools.abort_with "#{file} does not name #{DEFAULT_URL}" unless content.include?(DEFAULT_URL)
  File.write(file, content.gsub(DEFAULT_URL, url))
end
