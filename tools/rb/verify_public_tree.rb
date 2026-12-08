#!/usr/bin/env ruby
# frozen_string_literal: true

# Last check before deploying: no published package may disappear or change by
# accident, and the tree must fit GitHub Pages.

require "digest"
require "pathname"
require_relative "package_tools"

public_dir = Pathname.new(ARGV.fetch(0, "public"))
previous_dir = Pathname.new(ARGV.fetch(1, "gh-pages-current"))
published_type = ARGV.fetch(2, "")

SIZE_WARNING = 800 * 1000 * 1000
SIZE_LIMIT = 950 * 1000 * 1000

# Directory listings are regenerated on every build and are not compared.
def contents(root, directory)
  root.join(directory).glob("**/*").select(&:file?)
      .reject { |file| file.basename.to_s == "index.html" }
      .to_h { |file| [file.relative_path_from(root).to_s, Digest::SHA256.file(file).hexdigest] }
end

# An Arch publication leaves APT and RPM byte for byte as they were.
if published_type == "arch"
  %w[deb rpm].each do |directory|
    before = contents(previous_dir, directory)
    after = contents(public_dir, directory)
    changed = before.reject { |path, digest| after[path] == digest }.keys
    PackageTools.abort_with "Arch publication changed #{changed.first(10).join(", ")}" unless changed.empty?
  end
end

# DEB and RPM files are never removed by any publication.
%w[deb rpm].each do |directory|
  lost = previous_dir.join(directory).glob("**/*.{deb,rpm}")
                     .map { |file| file.relative_path_from(previous_dir).to_s }
                     .reject { |path| public_dir.join(path).file? }
  PackageTools.abort_with "Published packages would be removed: #{lost.first(10).join(", ")}" unless lost.empty?
end

size = public_dir.glob("**/*").select(&:file?).sum(&:size)
megabytes = size / 1000 / 1000
PackageTools.abort_with "Published tree has #{megabytes} MB, above the GitHub Pages limit" if size > SIZE_LIMIT
PackageTools.warn "Published tree has #{megabytes} MB; GitHub Pages is limited to 1 GB" if size > SIZE_WARNING
PackageTools.info "Published tree verified (#{megabytes} MB)"
