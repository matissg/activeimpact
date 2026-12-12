# frozen_string_literal: true

require_relative "verification/spec_plan"

module ActiveImpact
  class SpecPlan < Verification::SpecPlan
    def initialize(changes, affected: [])
      super(root: changes.root, paths: changes.paths, affected: affected)
    end

    def to_h
      {targets: targets, unmapped: unmapped, mappings: mappings}
    end
  end
end
