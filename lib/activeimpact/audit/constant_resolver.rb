# frozen_string_literal: true

require_relative "mixin_index"

module ActiveImpact
  class Audit::ConstantResolver
    def initialize(index, historical:, changed_paths:)
      @index = index
      @changed_paths = changed_paths&.to_set
      @unresolved_prefixes = []
      @owners = Hash.new { |hash, key| hash[key] = {} }
      index.files.each do |path, row|
        row[:constants].each { |name| @owners[name][path] = false } unless Audit.test?(path, layout: index.layout)
      end
      historical.each { |name, paths| paths.each { |path| @owners[name][path] = true unless @owners[name].key?(path) } }
      @mixins = Audit::MixinIndex.new(index, @owners) { |ref| qualified_name(ref) }
    end

    def targets(path, ref)
      name = qualified_name(ref)
      inherited = resolve_implicit(path, ref) if name == ref.name && ref.lookup && ref.kind != :include
      return inherited if inherited
      return resolve_owners(path, ref, @owners[name]) if @owners.key?(name)
      return {} if ref.kind == :include && @index.namespaces.key?(name)
      scope_length = name.length - ref.name.delete_prefix("::").length
      return {} if scope_length.zero? && %i[dynamic contextual scheduled].include?(ref.kind)

      prefixes = constant_prefixes(name, scope_length)
      return {} if prefixes.empty?
      resolve_nested(path, ref, name, prefixes, lexical: scope_length.positive?)
    end

    def warn_affected_prefixes(affected)
      @unresolved_prefixes.each do |row|
        next unless affected.include?(row[:path]) || row[:owners].any? { |owner| affected.include?(owner) }
        @index.warn(path: row[:path], line: row[:line], kind: :unresolved_constant_prefix, message: row[:message])
      end
    end

    private

    def resolve_implicit(path, ref)
      candidates = @mixins.candidates(path, ref, ref.lookup.owner, ref.name)
      return unless candidates.possible

      anchor = resolve_owners(path, ref, @owners.fetch(ref.scopes.first, {}))
      inherited = resolve_included(path, ref, anchor, candidates)
      keep_fallback = candidates.uncertain || candidates.pending
      return inherited unless inherited.empty? || keep_fallback

      fallback = keep_fallback ? @owners.fetch(ref.name, {}) : {}
      prefixes = (keep_fallback && fallback.empty?) ? prefix_paths(constant_prefixes(ref.name, 0)) : []
      if candidates.uncertain || inherited.empty? || prefixes.any?
        remember_uncertainty(path, ref, candidates, anchor.keys | fallback.keys | prefixes)
      end
      inherited.merge(resolve_owners(path, ref, fallback, related: candidates.providers.keys))
    end

    def resolve_nested(path, ref, name, prefixes, lexical:)
      prefix = prefixes.first
      anchor = resolve_owners(path, ref, @owners.fetch(prefix, {}))
      candidates = @mixins.candidates(path, ref, prefix, name.delete_prefix("#{prefix}::"))
      inherited = resolve_included(path, ref, anchor, candidates)
      if inherited.empty? || candidates.uncertain
        remember_uncertainty(path, ref, candidates, prefix_paths(prefixes))
      end
      return inherited if inherited.any?
      return {} unless lexical && !Audit.test?(path, layout: @index.layout)
      anchor
    end

    def resolve_included(path, ref, anchor, candidates)
      return {} if anchor.empty? || candidates.constants.empty?
      return {} if resolve_owners(path, ref, candidates.providers, related: candidates.constants.keys).empty?
      inherited = resolve_owners(path, ref, candidates.constants, related: candidates.providers.keys)
      inherited.empty? ? {} : anchor.merge(inherited)
    end

    def remember_uncertainty(path, ref, candidates, anchors)
      owners = anchors | candidates.providers.keys | candidates.constants.keys
      reason = (candidates.uncertain || candidates.pending) ? "depends on which includes have run. Review providers in" : "has no exact owner; a prefix matches"
      @unresolved_prefixes << {path: path, line: ref.line, owners: owners,
        message: "#{ref.name} #{reason} #{owners.sort.join(", ")}"}
    end

    def qualified_name(ref)
      name = ref.name.delete_prefix("::")
      return name if ref.scopes.empty? || ref.name.start_with?("::")

      head = name.partition("::").first
      ref.scopes.each do |scope|
        qualified = "#{scope}::#{name}"
        # A lexical head shadows the entire outer path.
        return qualified if known_constant?(qualified, ref.kind) || known_constant?("#{scope}::#{head}", :include)
        # A namespace-only declaration may be indexed through a nested owner.
        return qualified if head != name && constant_prefixes(qualified, scope.length + 2).any?
      end
      name
    end

    def known_constant?(name, kind)
      @owners.key?(name) || (kind == :include && @index.namespaces.key?(name))
    end

    def constant_prefixes(name, scope_length)
      prefixes = []
      while (name = name.rpartition("::").first).length > scope_length
        prefixes << name if @owners.key?(name)
      end
      prefixes
    end

    def prefix_paths(prefixes)
      prefixes.flat_map { |prefix| @owners.fetch(prefix).keys }
    end

    def resolve_owners(source, ref, owners, related: [])
      roots = owners.keys.map { |path| @index.layout.owner(path) }.uniq
      return owners if roots.size <= 1
      if relevant_ambiguity?(source, owners.keys + related)
        @index.warn(path: source, line: ref.line, kind: :ambiguous_reference,
          message: "#{ref.name} has definitions in multiple project roots")
      end
      {}
    end

    def relevant_ambiguity?(source, owners)
      return true unless @changed_paths
      @changed_paths.include?(source) || owners.any? { |path| @changed_paths.include?(path) }
    end
  end
end
