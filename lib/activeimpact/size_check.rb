# frozen_string_literal: true

module ActiveImpact
  class SizeCheck
    METHOD_LIMIT = 15
    TYPE_LIMIT = 150

    def initialize(changes, method_limit: METHOD_LIMIT, type_limit: TYPE_LIMIT, previous_limits: nil, index: nil)
      @changes = changes
      @method_limit = method_limit
      @type_limit = type_limit
      @previous_limits = previous_limits || {method_limit: method_limit, type_limit: type_limit}
      @index = index
    end

    def findings
      @changes.files.keys.sort.flat_map do |path|
        next [] unless @changes.layout.source?(path)
        next [] unless ProjectFiles.file?(@changes.root, path)
        definitions = current_entries(path)
        next [] unless definitions
        compare(path, definitions, @changes.previous(path))
      end
    end

    def violations
      findings.filter_map do |finding|
        next unless finding[:code] == :size_growth
        "#{finding[:path]}:#{finding[:line]}: #{finding[:name]} has #{finding[:current_size]} lines (limit #{finding[:limit]}, allowed here #{finding[:allowed]}; #{finding[:previous_size] || "new"} → #{finding[:current_size]}, #{delta(finding[:signed_change])}); previous excess #{finding[:previous_excess] || "unknown"}, required reduction #{finding[:required_reduction]}"
      end
    end

    private

    def current_entries(path)
      return @index.definitions.fetch(path) if @index&.definitions&.key?(path)
      Definitions.new(File.binread(File.join(@changes.root, path)), path).entries
    end

    def limit(entry)
      (entry.kind == :method) ? @method_limit : @type_limit
    end

    def previous_limit(entry)
      key = (entry.kind == :method) ? :method_limit : :type_limit
      @previous_limits.fetch(key, limit(entry))
    end

    def compare(path, definitions, previous)
      baseline = previous && previous_entries(path, previous).reject(&:namespace)
      current = definitions.reject(&:namespace)
      current.group_by { |entry| [entry.kind, entry.name] }.flat_map do |key, group|
        compare_group(path, group, baseline&.select { |entry| [entry.kind, entry.name] == key }, previous)
      end
    end

    def compare_group(path, current, previous, source)
      previous ||= []
      matches = matched_definitions(current, previous)
      findings = matches.filter_map { |entry, old| size_finding(path, entry, old, :matched_baseline) }
      current_left = unmatched(current, matches, 0)
      previous_left = unmatched(previous, matches, 1)
      current_left.each do |entry|
        finding = unmatched_finding(path, entry, current_left, previous_left, source)
        findings << finding if finding
      end
      findings
    end

    def matched_definitions(current, previous)
      by_line = unique_matches(current, previous) { |entry| entry.line }
      current_left = unmatched(current, by_line, 0)
      previous_left = unmatched(previous, by_line, 1)
      by_line + unique_matches(current_left, previous_left) { |entry| entry.lines }
    end

    def unique_matches(current, previous, &key)
      previous_by_key = previous.group_by(&key)
      current.group_by(&key).filter_map do |value, entries|
        matches = previous_by_key[value]
        [entries.first, matches.first] if entries.one? && matches&.one?
      end
    end

    def unmatched(entries, matches, index)
      used = matches.map { |pair| pair[index] }.to_set
      entries.reject { |entry| used.include?(entry) }
    end

    def unmatched_finding(path, entry, current, previous, source)
      if current.one? && previous.one?
        return size_finding(path, entry, previous.first, :matched_baseline)
      end
      status = previous.empty? ? baseline_status(path, source) : :ambiguous_baseline
      size_finding(path, entry, nil, status)
    end

    def baseline_status(path, source)
      return :new_definition unless source.nil?
      return :missing_baseline if @changes.files.fetch(path)
      :new_definition
    end

    def size_finding(path, entry, old, baseline_status)
      return if entry.lines <= limit(entry) && !old_debt?(entry, old)
      status = size_status(entry, old, baseline_status)
      return unless status
      evidence = size_evidence(entry, old, baseline_status)
      {code: (evidence[:allowed] && entry.lines > evidence[:allowed]) ? :size_growth : :existing_size_debt,
       path: path, line: entry.line, name: entry.name, kind: entry.kind,
       **evidence, change_status: status}
    end

    def size_evidence(entry, old, baseline_status)
      allowed = allowed_size(entry, old, baseline_status)
      previous_excess = old && [old.lines - previous_limit(entry), 0].max
      {previous_size: old&.lines, current_size: entry.lines,
       signed_change: old && entry.lines - old.lines,
       previous_limit: old && previous_limit(entry), limit: limit(entry), allowed: allowed,
       previous_excess: previous_excess, existing_debt: existing_debt(previous_excess, baseline_status),
       required_reduction: allowed && [entry.lines - allowed, 0].max}
    end

    def allowed_size(entry, old, baseline_status)
      return if baseline_status == :ambiguous_baseline
      (old && old.lines > limit(entry)) ? old.lines : limit(entry)
    end

    def existing_debt(previous_excess, baseline_status)
      return previous_excess.positive? if previous_excess
      false if baseline_status == :new_definition
    end

    def old_debt?(entry, old)
      old && old.lines > previous_limit(entry)
    end

    def size_status(entry, old, baseline_status)
      return baseline_status if !old && entry.lines > limit(entry)
      return unless old_debt?(entry, old) || entry.lines > limit(entry)
      return :resolved if old_debt?(entry, old) && entry.lines <= limit(entry) && entry.lines < old.lines
      return :improved if entry.lines < old.lines
      return :limit_changed if previous_limit(entry) != limit(entry) && entry.lines == old.lines
      return :unchanged if entry.lines == old.lines
      return :first_crossing if old.lines <= previous_limit(entry) && entry.lines > limit(entry)
      :growth_of_existing_debt
    end

    def delta(value)
      return "no baseline" unless value
      value.positive? ? "+#{value}" : value.to_s
    end

    def previous_entries(path, source)
      original_path = @changes.files.fetch(path)
      previous = @index&.previous_definitions&.fetch(original_path, nil)
      raise previous if previous.is_a?(Exception)
      previous || Definitions.new(source, path).entries
    end
  end
end
