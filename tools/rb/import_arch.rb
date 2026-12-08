#!/usr/bin/env ruby
# frozen_string_literal: true

# Copies validated pacman packages into public/arch/x86_64. Published files are
# immutable: importing the same file again is a no-op, and a different file with a
# published name is an error (the source must bump pkgrel).

require "fileutils"
require "pathname"
require_relative "package_tools"
require_relative "pacman_package"
require_relative "publishers"

public_dir = Pathname.new(ARGV.fetch(0, "public"))
input_dir = Pathname.new(ARGV.fetch(1, "tmp-arch"))
repository = ENV.fetch("SOURCE_REPOSITORY") { PackageTools.abort_with "SOURCE_REPOSITORY is required" }
allowed = Publishers.find(repository)&.fetch("packages", nil) or
  PackageTools.abort_with "#{repository} cannot publish Arch packages"
expected_tag = ENV.fetch("RELEASE_TAG", "").delete_prefix("v")

PackageTools.command!("bsdtar")
PackageTools.command!("zstd")

# SHA256SUMS shipped with the packages is verified when present.
sums = PackageTools.files(input_dir, "**/SHA256SUMS").flat_map do |file|
  file.each_line.map { |line| line.split(" ", 2).map(&:strip) }
end
sums = sums.to_h { |digest, name| [name.to_s.delete_prefix("*"), digest] }

files = PackageTools.files(input_dir, "**/*.pkg.tar.zst")
files = files.reject do |file|
  next false unless file.basename.to_s.match?(/-debug-[^-]+-[^-]+-[^-]+\.pkg\.tar\.zst\z/)

  PackageTools.warn "Ignoring debug package #{file.basename}"
  true
end
PackageTools.abort_with "No Arch packages found in #{input_dir}" if files.empty?

packages = files.map { |file| PacmanPackage.new(file) }
target_dir = public_dir.join("arch", "x86_64")

# Every package is checked before the first one is copied.
pending = {}
packages.each do |package|
  file_name = package.path.basename.to_s
  PackageTools.abort_with "#{repository} cannot publish #{package.name}" unless allowed.include?(package.name)
  if package.pkgver.match?(/\A0\.0\.0/)
    PackageTools.abort_with "#{file_name}: 0.0.0 is a development version and is never published"
  end
  if !expected_tag.empty? && package.pkgver != expected_tag
    PackageTools.abort_with "#{file_name} does not match release tag #{expected_tag}"
  end
  if sums.key?(file_name) && sums[file_name] != package.sha256
    PackageTools.abort_with "#{file_name} does not match SHA256SUMS"
  end

  published = target_dir.join(file_name)
  existing = published.file? ? PacmanPackage.new(published).sha256 : pending[file_name]&.sha256
  if existing.nil?
    pending[file_name] = package
  elsif existing == package.sha256
    PackageTools.info "#{file_name} is already published"
  else
    PackageTools.abort_with "#{file_name} is already published with different content; bump pkgrel"
  end
end

FileUtils.mkdir_p(target_dir)
pending.each do |file_name, package|
  PackageTools.info "Importing #{file_name}"
  FileUtils.cp(package.path, target_dir.join(file_name))
  # A leftover signature would belong to another file.
  FileUtils.rm_f(target_dir.join("#{file_name}.sig"))
end
