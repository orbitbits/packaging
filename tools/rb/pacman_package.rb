# frozen_string_literal: true

require "digest"
require_relative "package_tools"

# Reads pacman package files without extracting or executing anything from them.
class PacmanPackage
  FILE_NAME = /\A(?<name>[a-z0-9@_+][a-z0-9@._+-]*)-(?<version>[A-Za-z0-9._+]+-[0-9]+(?:\.[0-9]+)?)-(?<arch>any|x86_64)\.pkg\.tar\.zst\z/
  # GitHub rejects files above this size.
  MAX_SIZE = 100 * 1024 * 1024

  attr_reader :path, :name, :version, :arch, :depends, :provides

  def initialize(path)
    @path = path
    match = FILE_NAME.match(path.basename.to_s) or invalid("unexpected file name")
    invalid("not a regular file") if path.symlink? || !path.file?
    invalid("larger than #{MAX_SIZE / 1024 / 1024} MiB") if path.size > MAX_SIZE

    info = pkginfo
    @name = info.fetch("pkgname", []).first
    @version = info.fetch("pkgver", []).first
    @arch = info.fetch("arch", []).first
    @depends = info.fetch("depend", [])
    @provides = info.fetch("provides", [])
    return if [name, version, arch] == [match[:name], match[:version], match[:arch]]

    invalid(".PKGINFO does not match the file name")
  end

  def pkgver
    version.sub(/-[^-]+\z/, "")
  end

  def sha256
    Digest::SHA256.file(path).hexdigest
  end

  # Same ordering as pacman's vercmp for versions without an epoch.
  def self.vercmp(left, right)
    left_version, _, left_release = left.rpartition("-").then { |v, s, r| s.empty? ? [r, s, nil] : [v, s, r] }
    right_version, _, right_release = right.rpartition("-").then { |v, s, r| s.empty? ? [r, s, nil] : [v, s, r] }
    result = segment_compare(left_version, right_version)
    return result unless result.zero? && left_release && right_release

    segment_compare(left_release, right_release)
  end

  def self.segment_compare(left, right)
    return 0 if left == right

    until left.empty? || right.empty?
      left_gap = left[/\A[^A-Za-z0-9]*/]
      right_gap = right[/\A[^A-Za-z0-9]*/]
      left = left[left_gap.length..]
      right = right[right_gap.length..]
      break if left.empty? || right.empty?
      return left_gap.length <=> right_gap.length if left_gap.length != right_gap.length

      numeric = left.match?(/\A[0-9]/)
      pattern = numeric ? /\A[0-9]*/ : /\A[A-Za-z]*/
      left_part = left[pattern]
      right_part = right[pattern]
      return numeric ? 1 : -1 if right_part.empty?

      a = numeric ? left_part.sub(/\A0+/, "") : left_part
      b = numeric ? right_part.sub(/\A0+/, "") : right_part
      result = numeric && a.length != b.length ? a.length <=> b.length : a <=> b
      return result unless result.zero?

      left = left[left_part.length..]
      right = right[right_part.length..]
    end
    return 0 if left.empty? && right.empty?

    (left.empty? && !right.match?(/\A[A-Za-z]/)) || left.match?(/\A[A-Za-z]/) ? -1 : 1
  end

  private

  def invalid(reason)
    PackageTools.abort_with "Invalid package #{path.basename}: #{reason}"
  end

  def pkginfo
    PackageTools.capture!("zstd", "--test", "--quiet", path.to_s)
    text = PackageTools.capture!("bsdtar", "-xOqf", path.to_s, ".PKGINFO")
    text.each_line.with_object(Hash.new { |hash, key| hash[key] = [] }) do |line, info|
      key, value = line.chomp.split(" = ", 2)
      info[key] << value if value
    end.to_h
  end
end
