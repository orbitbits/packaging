#!/usr/bin/env ruby
# frozen_string_literal: true

require "fileutils"
require "pathname"

output_dir = Pathname.new(ARGV.fetch(0, "public"))
# Repositories to rebuild. Publishing one format must not rewrite the others.
targets = ENV.fetch("BUILD_TARGETS", "deb rpm arch").split

FileUtils.mkdir_p([output_dir.join("deb"), output_dir.join("rpm"), output_dir.join("arch", "x86_64")])

builders = {
  "deb" => ["tools/rb/build_apt_repo.rb", output_dir.join("deb")],
  "rpm" => ["tools/rb/build_rpm_repo.rb", output_dir.join("rpm")],
  "arch" => ["tools/rb/build_arch_repo.rb", output_dir.join("arch", "x86_64")]
}

targets.each do |target|
  script, directory = builders.fetch(target)
  system("ruby", script, directory.to_s, exception: true)
end
system("ruby", "tools/rb/write_client_configs.rb", output_dir.to_s, exception: true)
