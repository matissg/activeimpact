# frozen_string_literal: true

require_relative "source_group"

module ActiveImpact
  module Architecture
    class ReviewLeads
      def initialize(files, relationships, callers, layout: nil)
        @files, @relationships, @callers, @layout = files, relationships, callers, layout
      end

      def to_a
        [dependency, method_decisions, production_callers].compact
      end

      private

      def dependency
        row = @relationships.select { |item| item[:evidence] == :static }.group_by { |item| item[:from] }
          .map { |group, links| [group, links.size] }.min_by { |group, count| [-count, group] }
        return unless row && row[1].positive?
        {kind: "group_dependencies", location: row[0], metric: "outgoing static group relationships",
         value: row[1], reason: "depends on #{row[1]} distinct source groups"}
      end

      def method_decisions
        methods = @files.reject { |file| SourceGroup.test?(file[:path], layout: @layout) }.flat_map do |file|
          file[:methods].map { |method| method.merge(path: file[:path]) }
        end
        row = methods.min_by { |item| [-item[:decisions], -item[:lines], item[:path], item[:name]] }
        return unless row && row[:decisions].positive?
        {kind: "method_decisions", location: "#{row[:path]}:#{row[:line]}", method: row[:name],
         metric: "decisions", value: row[:decisions], reason: "highest decision count in the current index"}
      end

      def production_callers
        row = @callers.map { |path, callers| [path, callers.size] }.min_by { |path, count| [-count, path] }
        return unless row && row[1] > 1
        {kind: "production_callers", location: row[0], metric: "distinct production caller files",
         value: row[1], reason: "referenced by #{row[1]} production files"}
      end
    end
  end
end
