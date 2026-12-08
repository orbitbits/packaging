#!/usr/bin/env ruby
# frozen_string_literal: true

require "fileutils"
require "open3"
require "pathname"
require "tmpdir"
require_relative "package_tools"

output_dir = Pathname.new(ARGV.fetch(0, "public")).expand_path

PackageTools.command!("createrepo_c")
rpm_files = output_dir.glob("**/*.rpm").select(&:file?)

if rpm_files.empty?
  PackageTools.warn "No RPM packages found under #{output_dir}"
  exit 0
end

def sign_repomd(path)
  return unless ENV.fetch("SIGN_REPO", "false") == "true"

  PackageTools.command!("gpg")
  fingerprint = ENV.fetch("GPG_FINGERPRINT") { PackageTools.abort_with "GPG_FINGERPRINT is required when SIGN_REPO=true" }
  passphrase_file = ENV.fetch("GPG_PASSPHRASE_FILE") { PackageTools.abort_with "GPG_PASSPHRASE_FILE is required when SIGN_REPO=true" }

  PackageTools.run!(
    "gpg", "--batch", "--pinentry-mode", "loopback",
    "--passphrase-file", passphrase_file,
    "--local-user", fingerprint,
    "--yes", "--detach-sign", "--armor",
    path.to_s
  )
end

# True when the package carries a valid signature from a key in the keyring.
# rpmkeys also succeeds for unsigned packages, so the output has to be checked.
def signed_with_our_key?(keyring, rpm_file)
  output, status = Open3.capture2e("rpmkeys", "--dbpath", keyring, "--checksig", rpm_file.to_s)
  status.success? && output.include?("signatures OK")
end

if ENV.fetch("SIGN_RPMS", "false") == "true"
  PackageTools.command!("rpm")
  PackageTools.command!("rpmkeys")
  PackageTools.command!("gpg")
  fingerprint = ENV.fetch("GPG_FINGERPRINT") { PackageTools.abort_with "GPG_FINGERPRINT is required when SIGN_RPMS=true" }
  passphrase_file = ENV.fetch("GPG_PASSPHRASE_FILE") { PackageTools.abort_with "GPG_PASSPHRASE_FILE is required when SIGN_RPMS=true" }

  # Keep rpm's own signing command, whose argument format differs between
  # versions, and only add the options needed to sign without a terminal.
  File.write(
    File.join(Dir.home, ".rpmmacros"),
    <<~MACROS
      %_signature gpg
      %_gpg_name #{fingerprint}
      %_gpg_path #{File.join(Dir.home, ".gnupg")}
      %_gpg_sign_cmd_extra_args --batch --no-tty --pinentry-mode loopback --passphrase-file #{passphrase_file}
    MACROS
  )

  Dir.mktmpdir("rpm-keyring") do |keyring|
    public_key = File.join(keyring, "key.asc")
    File.write(public_key, PackageTools.capture!("gpg", "--batch", "--export", "--armor", fingerprint))
    PackageTools.run!("rpmkeys", "--dbpath", keyring, "--import", public_key)

    rpm_files.each do |rpm_file|
      # Published packages stay byte for byte identical.
      next if signed_with_our_key?(keyring, rpm_file)

      PackageTools.info "Signing RPM #{rpm_file.basename}"
      # --resign also replaces a signature made with another key.
      PackageTools.run!("rpm", "--resign", rpm_file.to_s)
      next if signed_with_our_key?(keyring, rpm_file)

      PackageTools.abort_with "#{rpm_file.basename} has no valid signature after signing"
    end
  end
end

PackageTools.info "Generating aggregate RPM metadata for #{output_dir}"
PackageTools.run!("createrepo_c", "--no-database", output_dir.to_s)
sign_repomd(output_dir.join("repodata", "repomd.xml"))

rpm_files.map(&:dirname).uniq.sort.each do |dir|
  next if dir == output_dir

  PackageTools.info "Generating RPM metadata for #{dir}"
  PackageTools.run!("createrepo_c", "--no-database", dir.to_s)
  sign_repomd(dir.join("repodata", "repomd.xml"))
end
