# frozen_string_literal: true

module ActiveImpact
  class SizeCheck
    METHOD_LIMIT = 15
    TYPE_LIMIT = 150

    def initialize(changes, method_limit: METHOD_LIMIT, type_limit: TYPE_LIMIT, current_definitions: {})
      @changes = changes
      @method_limit = method_limit
      @type_limit = type_limit
      @current_definitions = current_definitions
    end

    def findings
      @changes.files.keys.sort.flat_map do |path|
        next [] unless path.start_with?("app/", "lib/") && path.end_with?(".rb")
        next [] unless ProjectFiles.file?(@changes.root, path)
        definitions = current_entries(path)
        next [] unless definitions
        compare(path, definitions, @changes.previous(path))
      end
    end

    def violations
      findings.filter_map do |finding|
        next unless finding[:code] == :size_growth
        "#{finding[:path]}:#{finding[:line]}: #{finding[:name]} has #{finding[:lines]} lines (limit #{finding[:limit]}, allowed here #{finding[:allowed]})"
      end
    end

    private

    def current_entries(path)
      return @current_definitions.fetch(path) if @current_definitions.key?(path)
      Definitions.new(File.binread(File.join(@changes.root, path)), path).entries
    end

    def oversized(definitions)
      definitions.reject(&:namespace).select { |entry| entry.lines > limit(entry) }
        .sort_by { |entry| -entry.lines }
        .group_by { |entry| [entry.kind, entry.name] }
    end

    def limit(entry)
      (entry.kind == :method) ? @method_limit : @type_limit
    end

    def compare(path, definitions, previous)
      baseline = previous ? oversized(Definitions.new(previous, path).entries) : {}
      oversized(definitions).flat_map do |key, group|
        group.zip(baseline.fetch(key, [])).filter_map do |entry, old|
          allowed = old&.lines || limit(entry)
          next if entry.lines <= limit(entry)
          {code: (entry.lines > allowed) ? :size_growth : :existing_size_debt,
           path: path, line: entry.line, name: entry.name, kind: entry.kind,
           lines: entry.lines, limit: limit(entry), allowed: allowed}
        end
      end
    end
  end
end
