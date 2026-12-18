# frozen_string_literal: true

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
      @mixins = mixin_references
    end

    def targets(path, ref)
      name = qualified_name(ref)
      if name == ref.name && (owner = implicit_mixin_owner(ref))
        return resolve_nested(path, ref, "#{owner}::#{name}", [owner], lexical: false)
      end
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
        @index.warn(path: row[:path], line: row[:line], kind: :unresolved_constant_prefix,
          message: "#{row[:name]} has no exact owner; a prefix matches #{row[:owners].join(", ")}")
      end
    end

    private

    def mixin_references
      @index.references.each_with_object(Hash.new { |hash, owner| hash[owner] = [] }) do |(path, refs), result|
        next if Audit.test?(path, layout: @index.layout)
        refs.each { |ref| result[ref.scopes.first] << ref if ref.kind == :include && ref.scopes.first }
      end
    end

    def implicit_mixin_owner(ref)
      return if %i[include dynamic contextual scheduled].include?(ref.kind)
      owner = ref.scopes.first
      return unless @mixins.key?(owner)

      head = ref.name.partition("::").first
      matches = @mixins[owner].any? do |mixin|
        name = qualified_name(mixin)
        known_constant?("#{name}::#{head}", :include) || @owners.key?("#{name}::#{ref.name}")
      end
      owner if matches
    end

    def resolve_nested(path, ref, name, prefixes, lexical:)
      prefix = prefixes.first
      anchor = resolve_owners(path, ref, @owners.fetch(prefix, {}))
      mixin, included = included_constant_candidates(prefix, name.delete_prefix("#{prefix}::"))
      if anchor.any? && included.any? && resolve_owners(path, ref, mixin, related: included.keys).any?
        inherited = resolve_owners(path, ref, included, related: mixin.keys)
        return anchor.merge(inherited) if inherited.any?
      end

      owners = prefixes.flat_map { |part| @owners.fetch(part, {}).keys } | mixin.keys | included.keys
      @unresolved_prefixes << {path: path, line: ref.line, name: ref.name, owners: owners.sort}
      return {} unless lexical && !Audit.test?(path, layout: @index.layout)
      anchor
    end

    def included_constant_candidates(owner, suffix)
      mixins = @mixins.fetch(owner, [])
      return [{}, {}] if mixins.empty?
      local_head = "#{owner}::#{suffix.partition("::").first}"
      return [@index.namespaces[local_head], {}] if @index.namespaces.key?(local_head)

      return [possible_mixin_paths(mixins, suffix), {}] unless mixins.one?
      name = qualified_name(mixins.first)
      included = @owners.fetch("#{name}::#{suffix}", {})
      mixin = indexed_paths(name)
      mixin.merge!(indexed_paths("#{name}::#{suffix.partition("::").first}")) if included.empty?
      [mixin, included]
    end

    def possible_mixin_paths(mixins, suffix)
      mixins.each_with_object({}) do |ref, paths|
        name = qualified_name(ref)
        paths.merge!(indexed_paths(name))
        paths.merge!(indexed_paths("#{name}::#{suffix.partition("::").first}"))
        paths.merge!(@owners.fetch("#{name}::#{suffix}", {}))
      end
    end

    def indexed_paths(name)
      @index.namespaces.fetch(name, {}).merge(@owners.fetch(name, {}))
    end

    def qualified_name(ref)
      name = ref.name.delete_prefix("::")
      return name if ref.scopes.empty? || ref.name.start_with?("::")

      head = name.partition("::").first
      ref.scopes.each do |scope|
        next unless scope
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
