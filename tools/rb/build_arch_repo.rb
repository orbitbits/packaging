#!/usr/bin/env ruby
# frozen_string_literal: true

# Builds the signed pacman database of public/arch/x86_64.
#
# - The database lists, for each package, the newest version whose ARGVUS
#   dependencies are satisfied by the database itself, so that an incomplete set of
#   releases never breaks `pacman -Syu`.
# - Only the newest ARCH_KEEP_VERSIONS versions of each package are kept.
# - `repo-add` never sees the private key. With ARCH_TOOLS_IMAGE it runs in a
#   container without network; packages and databases are signed on the host.

require "fileutils"
require "pathname"
require_relative "package_tools"
require_relative "pacman_package"

repo_dir = Pathname.new(ARGV.fetch(0, "public/arch/x86_64")).expand_path
repo_name = ENV.fetch("ARCH_REPO_NAME", "orbitbits")
keep = Integer(ENV.fetch("ARCH_KEEP_VERSIONS", "3"))
image = ENV.fetch("ARCH_TOOLS_IMAGE", "")
sign = ENV.fetch("SIGN_REPO", "false") == "true"
internal = /\Aargvus(-|\z)/

files = repo_dir.glob("*.pkg.tar.zst")
if files.empty?
  PackageTools.warn "No Arch packages under #{repo_dir}"
  exit 0
end

def gpg(*args)
  fingerprint = ENV.fetch("GPG_FINGERPRINT") { PackageTools.abort_with "GPG_FINGERPRINT is required when SIGN_REPO=true" }
  passphrase = ENV.fetch("GPG_PASSPHRASE_FILE") { PackageTools.abort_with "GPG_PASSPHRASE_FILE is required when SIGN_REPO=true" }
  PackageTools.run!(
    "gpg", "--batch", "--yes", "--pinentry-mode", "loopback",
    "--passphrase-file", passphrase, "--local-user", fingerprint, *args
  )
end

def signature(path)
  Pathname.new("#{path}.sig")
end

# Splits `name>=1.0` into name, operator and version.
def relation(text)
  text.match(/\A([^<>=]+)(?:(<=|>=|=|<|>)(.+))?\z/).captures
end

def satisfied?(dependency, selected)
  name, operator, wanted = relation(dependency)
  selected.any? do |package|
    offered = [[package.name, package.version]]
    offered += package.provides.map { |item| relation(item).values_at(0, 2) }
    offered.any? do |offered_name, version|
      next false unless offered_name == name
      next true unless operator
      next false unless version

      order = PacmanPackage.vercmp(version, wanted)
      { "<" => order.negative?, "<=" => order <= 0, "=" => order.zero?,
        ">=" => order >= 0, ">" => order.positive? }.fetch(operator)
    end
  end
end

# name => versions, newest first
versions = files.map { |file| PacmanPackage.new(file) }.group_by(&:name).transform_values do |list|
  list.sort { |a, b| PacmanPackage.vercmp(b.version, a.version) }
end

position = versions.transform_values { 0 }
loop do
  selected = position.filter_map { |name, index| versions[name][index] }
  broken = selected.find do |package|
    package.depends.any? { |dep| relation(dep).first.match?(internal) && !satisfied?(dep, selected) }
  end
  break unless broken

  missing = broken.depends.select { |dep| relation(dep).first.match?(internal) && !satisfied?(dep, selected) }
  PackageTools.warn "#{broken.name} #{broken.version} waits for: #{missing.join(", ")}"
  position[broken.name] += 1
end
selected = position.filter_map { |name, index| versions[name][index] }.sort_by(&:name)

versions.each_value do |list|
  list.drop(keep).each do |package|
    next if selected.include?(package)

    PackageTools.info "Removing old version #{package.path.basename}"
    FileUtils.rm_f([package.path, signature(package.path)])
  end
end

if sign
  PackageTools.command!("gpg")
  versions.values.flatten.select { |package| package.path.file? }.each do |package|
    if signature(package.path).file?
      PackageTools.run!("gpg", "--batch", "--verify", signature(package.path).to_s, package.path.to_s)
    else
      gpg("--detach-sign", "--no-armor", "--output", signature(package.path).to_s, package.path.to_s)
    end
  end
end

%w[db files].each do |kind|
  repo_dir.glob("#{repo_name}.#{kind}*").each { |path| FileUtils.rm_f(path) }
end

database = "#{repo_name}.db.tar.gz"
if selected.empty?
  PackageTools.warn "No package set is complete yet; publishing an empty database"
  ["#{repo_name}.db.tar.gz", "#{repo_name}.files.tar.gz"].each do |name|
    PackageTools.run!("bsdtar", "-czf", repo_dir.join(name).to_s, "-T", "/dev/null")
  end
else
  command = ["repo-add", database, *selected.map { |package| package.path.basename.to_s }]
  if image.empty?
    PackageTools.command!("repo-add")
    PackageTools.run!(*command, chdir: repo_dir.to_s)
  else
    PackageTools.run!(
      "docker", "run", "--rm", "--network", "none",
      "--user", "#{Process.uid}:#{Process.gid}",
      "--volume", "#{repo_dir}:/repo", "--workdir", "/repo",
      image, *command
    )
  end
end

# GitHub Pages does not serve symbolic links: publish real files.
%w[db files].each do |kind|
  archive = repo_dir.join("#{repo_name}.#{kind}.tar.gz")
  target = repo_dir.join("#{repo_name}.#{kind}")
  FileUtils.rm_f(target)
  FileUtils.cp(archive, target)
  next unless sign

  gpg("--detach-sign", "--no-armor", "--output", signature(archive).to_s, archive.to_s)
  FileUtils.cp(signature(archive), signature(target))
end
repo_dir.glob("*.old*").each { |path| FileUtils.rm_f(path) }

PackageTools.info "Database #{database}: #{selected.length} packages"
