# frozen_string_literal: true

module Registry
  PLUGINS = {"current" => "plugins/current"}.freeze

  def self.load(name)
    require_relative PLUGINS.fetch(name)
    constant_name = ["Plugins", "Current"].join("::")
    Object.const_get(constant_name).call
  end
end
