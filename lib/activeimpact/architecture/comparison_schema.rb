# frozen_string_literal: true

module ActiveImpact
  module Architecture
    SNAPSHOT_FIELDS = %i[analyzer_version complete groups reachability relationships totals warnings].freeze
    TOTAL_FIELDS = %i[indexed_files physical_lines methods long_methods application library tests specs test_support
      templates configuration migrations other].freeze
    CATEGORY_NAMES = %i[application library tests specs test_support templates configuration migrations other].freeze
    CATEGORY_METRIC_FIELDS = %i[files physical_lines].freeze
    GROUP_METRIC_FIELDS = %i[files physical_lines ruby_files ruby_lines template_files template_lines methods long_methods
      max_decisions].freeze
    GROUP_FIELDS = (GROUP_METRIC_FIELDS + [:max_method]).freeze
    METHOD_FIELDS = %i[path line name decisions body_lines].freeze
    RELATIONSHIP_FIELDS = %i[from to evidence].freeze
    REACHABILITY_FIELDS = %i[reachable dynamic_only spec_only without_references].freeze
    private_constant :SNAPSHOT_FIELDS, :TOTAL_FIELDS, :CATEGORY_NAMES, :CATEGORY_METRIC_FIELDS,
      :GROUP_METRIC_FIELDS, :GROUP_FIELDS, :METHOD_FIELDS, :RELATIONSHIP_FIELDS, :REACHABILITY_FIELDS
  end
end
