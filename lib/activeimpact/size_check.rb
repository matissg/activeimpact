# frozen_string_literal: true

module ActiveImpact
  class SizeCheck
    METHOD_LIMIT = 15
    TYPE_LIMIT = 150

    def initialize(changes, method_limit: METHOD_LIMIT, type_limit: TYPE_LIMIT)
      @changes = changes
      @method_limit = method_limit
      @type_limit = type_limit
    end

    def violations
      @changes.files.keys.sort.flat_map do |path|
        next [] unless path.start_with?("app/", "lib/") && path.end_with?(".rb")
        file = File.join(@changes.root, path)
        next [] unless File.file?(file) && !File.symlink?(file)
        compare(path, File.binread(file), @changes.previous(path))
      end
    end

    private

    def oversized(source, path)
      definitions = Definitions.new(source, path).entries.reject(&:namespace)
      definitions.select { |entry| entry.lines > limit(entry) }
        .sort_by { |entry| -entry.lines }
        .group_by { |entry| [entry.kind, entry.name] }
    end

    def limit(entry)
      (entry.kind == :method) ? @method_limit : @type_limit
    end

    def compare(path, source, previous)
      baseline = previous ? oversized(previous, path) : {}
      oversized(source, path).flat_map do |key, group|
        group.zip(baseline.fetch(key, [])).filter_map do |entry, old|
          allowed = old&.lines || limit(entry)
          next if entry.lines <= allowed
          "#{path}:#{entry.line}: #{entry.name} has #{entry.lines} lines (limit #{limit(entry)}, allowed here #{allowed})"
        end
      end
    end
  end
end
