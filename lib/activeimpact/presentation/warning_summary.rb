# frozen_string_literal: true

module ActiveImpact
  module Presentation
    class WarningSummary
      def initialize(changes:, impact:)
        paths = (changes.paths + impact.fetch(:affected, [])).to_set
        details = impact.fetch(:warning_details, [])
        global, scoped = details.partition { |warning| field(warning, :path).nil? || field(warning, :kind).to_s == "global" }
        relevant, other = scoped.partition { |warning| paths.include?(field(warning, :path)) }
        @scope = {relevant: relevant, global: global, other_count: other.size}
      end

      def to_h
        @scope
      end

      def text_lines(verbose:)
        return [] if verbose
        visible_rows.first(3).map { |_scope, warning| "Warning · #{warning_text(warning)}" } + omitted_text
      end

      def markdown_lines(verbose:)
        shown = verbose ? visible_rows : visible_rows.first(3)
        lines = shown.map { |scope, warning| yield("#{scope} warning: #{warning_text(warning)}") }
        lines << yield("#{rows.size - shown.size} more relevant or global warnings; use `--verbose` or `--json` for all.") if shown.size < rows.size
        lines
      end

      private

      def visible_rows
        [*@scope[:relevant].map { |warning| ["Relevant", warning] }, *@scope[:global].map { |warning| ["Global", warning] }]
      end

      def omitted_text
        count = rows.size - 3
        count.positive? ? ["#{count} more relevant or global warnings; use --verbose or --json for all."] : []
      end

      def rows
        visible_rows
      end

      def warning_text(warning)
        location = [field(warning, :path), field(warning, :line)].compact.join(":")
        [location, field(warning, :message)].compact.map(&:to_s).reject(&:empty?).join(": ")
      end

      def field(hash, key)
        hash[key] || hash[key.to_s]
      end
    end
  end
end
