# frozen_string_literal: true

require "yaml"

# Access to tools/config/publishers.yml.
module Publishers
  CONFIG = File.expand_path("../config/publishers.yml", __dir__)

  module_function

  def find(repository)
    YAML.safe_load_file(CONFIG).fetch("publishers")[repository]
  end
end
