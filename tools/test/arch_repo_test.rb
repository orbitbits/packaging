#!/usr/bin/env ruby
# frozen_string_literal: true

# Tests the pacman repository tooling with synthetic packages and a throwaway GPG
# key in a temporary directory. Needs bsdtar, zstd, gpg and repo-add.

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "../rb/pacman_package"

ROOT = File.expand_path("../..", __dir__)

class ArchRepoTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("arch-repo-test")
    @public = File.join(@dir, "public")
    @repo = File.join(@public, "arch", "x86_64")
    @env = { "GNUPGHOME" => File.join(@dir, "gnupg") }
    Dir.mkdir(@env["GNUPGHOME"], 0o700)
  end

  def teardown
    system(@env, "gpgconf", "--kill", "all")
    FileUtils.rm_rf(@dir)
  end

  def package(name, version, depends: [], provides: [], arch: "any", dir: "input", payload: "x")
    root = File.join(@dir, "build")
    FileUtils.rm_rf(root)
    FileUtils.mkdir_p(File.join(root, "usr/share", name))
    File.write(File.join(root, "usr/share", name, "data"), payload)
    info = ["pkgname = #{name}", "pkgbase = #{name}", "pkgver = #{version}", "arch = #{arch}", "size = 1"]
    info += depends.map { |item| "depend = #{item}" } + provides.map { |item| "provides = #{item}" }
    File.write(File.join(root, ".PKGINFO"), "#{info.join("\n")}\n")
    target = File.join(@dir, dir, "#{name}-#{version}-#{arch}.pkg.tar.zst")
    FileUtils.mkdir_p(File.dirname(target))
    assert system("bsdtar", "--zstd", "-cf", target, "-C", root, ".PKGINFO", "usr")
    target
  end

  def ruby(script, *args, env: {})
    output, status = Open3.capture2e(@env.merge(env), "ruby", File.join(ROOT, "tools/rb", script), *args)
    [output, status.success?]
  end

  def import(repository, dir = "input", env: {})
    ruby("import_arch.rb", @public, File.join(@dir, dir), env: env.merge("SOURCE_REPOSITORY" => repository))
  end

  def publish(repository, name, version, **options)
    FileUtils.rm_rf(File.join(@dir, "input"))
    package(name, version, **options)
    output, ok = import(repository)
    assert ok, output
  end

  def build(env: {})
    output, ok = ruby("build_arch_repo.rb", @repo, env: env)
    assert ok, output
    output
  end

  def database
    entries, = Open3.capture2("bsdtar", "-tf", File.join(@repo, "orbitbits.db"))
    entries.lines.map { |line| line.chomp.split("/").first }.uniq.sort
  end

  def published
    Dir.children(@repo).grep(/pkg\.tar\.zst\z/).sort
  end

  def test_import_is_idempotent_and_published_files_are_immutable
    publish("argvus/argvus-fonts", "argvus-fonts", "0.1.0-1")
    output, ok = import("argvus/argvus-fonts")
    assert ok, output
    assert_includes output, "already published"

    package("argvus-fonts", "0.1.0-1", dir: "changed", payload: "different")
    output, ok = import("argvus/argvus-fonts", "changed")
    refute ok
    assert_includes output, "bump pkgrel"
  end

  def test_rejects_other_packages_development_versions_and_mismatched_metadata
    package("argvus", "0.1.0-1")
    output, ok = import("argvus/argvus-fonts")
    refute ok
    assert_includes output, "cannot publish argvus"

    package("argvus-fonts", "0.0.0-1", dir: "dev")
    output, ok = import("argvus/argvus-fonts", "dev")
    refute ok
    assert_includes output, "development version"

    path = package("argvus-fonts", "0.1.0-1", dir: "renamed")
    File.rename(path, path.sub("0.1.0", "9.9.9"))
    output, ok = import("argvus/argvus-fonts", "renamed")
    refute ok
    assert_includes output, "does not match the file name"

    output, ok = import("evil/repository", "renamed")
    refute ok
    refute File.exist?(@repo), "nothing may be copied from rejected requests"
  end

  def test_products_publish_only_their_own_package
    %w[smog tildr].each { |name| publish("orbitbits/#{name}", name, "1.0.0-1", arch: "x86_64") }
    build
    assert_equal %w[smog-1.0.0-1 tildr-1.0.0-1], database

    package("smog", "1.0.1-1", dir: "other")
    output, ok = import("orbitbits/tildr", "other")
    refute ok
    assert_includes output, "cannot publish smog"
  end

  def test_rejects_symlinks_corrupt_files_wrong_sums_and_wrong_tag
    real = package("argvus-fonts", "0.1.0-1", dir: "real")
    FileUtils.mkdir_p(File.join(@dir, "link"))
    File.symlink(real, File.join(@dir, "link", File.basename(real)))
    _, ok = import("argvus/argvus-fonts", "link")
    refute ok

    FileUtils.mkdir_p(File.join(@dir, "corrupt"))
    File.write(File.join(@dir, "corrupt", File.basename(real)), "not a package")
    _, ok = import("argvus/argvus-fonts", "corrupt")
    refute ok

    File.write(File.join(@dir, "real", "SHA256SUMS"), "#{"0" * 64}  #{File.basename(real)}\n")
    output, ok = import("argvus/argvus-fonts", "real")
    refute ok
    assert_includes output, "SHA256SUMS"

    File.delete(File.join(@dir, "real", "SHA256SUMS"))
    output, ok = import("argvus/argvus-fonts", "real", env: { "RELEASE_TAG" => "v0.2.0" })
    refute ok
    assert_includes output, "release tag"
  end

  def test_database_waits_for_internal_dependencies
    publish("argvus/argvus", "argvus", "0.1.0-1", depends: ["argvus-fonts>=0.1.0", "bash"], arch: "x86_64")
    publish("argvus/argvus-icons", "argvus-icons", "0.1.0-1")
    output = build
    assert_includes output, "waits for: argvus-fonts>=0.1.0"
    assert_equal ["argvus-icons-0.1.0-1"], database

    publish("argvus/argvus-fonts", "argvus-fonts", "0.1.0-1", depends: ["argvus"])
    build
    assert_equal %w[argvus-0.1.0-1 argvus-fonts-0.1.0-1 argvus-icons-0.1.0-1], database

    # A newer release with a missing requirement keeps the previous one listed.
    publish("argvus/argvus", "argvus", "0.2.0-1", depends: ["argvus-fonts>=0.2.0"], arch: "x86_64")
    build
    assert_includes database, "argvus-0.1.0-1"
    refute_includes database, "argvus-0.2.0-1"
  end

  def test_empty_database_when_nothing_is_complete
    publish("argvus/argvus", "argvus", "0.1.0-1", depends: ["argvus-fonts"])
    build
    assert_empty database
    assert_equal 1, published.length
  end

  def test_keeps_three_versions_and_publishes_real_files
    %w[0.1.0-1 0.2.0-1 0.9.0-1 0.10.0-1 0.10.0-2].each do |version|
      publish("argvus/argvus-fonts", "argvus-fonts", version)
      build
    end
    assert_equal %w[0.10.0-1 0.10.0-2 0.9.0-1], published.map { |file| file[/\d+\.\d+\.\d+-\d+/] }
    assert_equal ["argvus-fonts-0.10.0-2"], database
    Dir.children(@repo).each { |file| refute File.symlink?(File.join(@repo, file)), file }
    refute(Dir.children(@repo).any? { |file| file.include?(".old") })
  end

  def test_signs_packages_and_database
    parameters = "Key-Type: eddsa\nKey-Curve: ed25519\nName-Real: Test\nExpire-Date: 0\n%no-protection\n%commit\n"
    _, status = Open3.capture2e(@env, "gpg", "--batch", "--generate-key", stdin_data: parameters)
    assert status.success?
    keys, = Open3.capture2(@env, "gpg", "--list-secret-keys", "--with-colons")
    File.write(File.join(@dir, "passphrase"), "\n")
    env = { "SIGN_REPO" => "true", "GPG_FINGERPRINT" => keys[/^fpr:+([0-9A-F]+):/, 1],
            "GPG_PASSPHRASE_FILE" => File.join(@dir, "passphrase") }

    publish("argvus/argvus-fonts", "argvus-fonts", "0.1.0-1")
    build(env: env)
    signature = File.join(@repo, "argvus-fonts-0.1.0-1-any.pkg.tar.zst.sig")
    first = File.binread(signature)
    build(env: env)
    assert_equal first, File.binread(signature), "published signatures are not replaced"

    %w[orbitbits.db orbitbits.files argvus-fonts-0.1.0-1-any.pkg.tar.zst].each do |file|
      _, status = Open3.capture2e(@env, "gpg", "--verify", File.join(@repo, "#{file}.sig"), File.join(@repo, file))
      assert status.success?, file
    end
  end

  def test_vercmp_matches_pacman
    skip "vercmp not installed" unless system("command -v vercmp > /dev/null")

    random = Random.new(Integer(ENV.fetch("SEED_VERCMP", "1")))
    atoms = %w[0 1 2 9 10 007 a b rc alpha . . _ +]
    Integer(ENV.fetch("VERCMP_CASES", "1500")).times do
      left, right = Array.new(2) { Array.new(random.rand(1..6)) { atoms.sample(random: random) }.join }
      left, right = ["#{left}-1", "#{right}-#{random.rand(1..2)}"]
      expected, = Open3.capture2("vercmp", left, right)
      assert_equal expected.to_i, PacmanPackage.vercmp(left, right), "#{left} #{right}"
    end
  end
end
