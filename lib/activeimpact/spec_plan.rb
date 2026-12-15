# frozen_string_literal: true

require_relative "verification/spec_plan"

module ActiveImpact
  class SpecPlan < Verification::SpecPlan
    def initialize(changes, affected: [])
      layout = changes.layout if changes.respond_to?(:layout)
      super(root: changes.root, paths: changes.paths, affected: affected, layout: layout)
    end

    def to_h
      {targets: targets, unmapped: unmapped, mappings: mappings}
    end
  end
end
