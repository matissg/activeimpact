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
      name = ref.name.delete_prefix("::")
      scopes = ref.name.start_with?("::") ? [] : ref.scopes
      scopes.each do |scope|
        qualified = "#{scope}::#{name}"
        return resolve_owners(path, ref, @owners[qualified]) if @owners.key?(qualified)
        owners = lexical_constant_owners(path, ref, scope, name)
        return owners if owners
      end
      return resolve_owners(path, ref, @owners[name]) if @owners.key?(name)
      return {} if %i[dynamic contextual scheduled].include?(ref.kind)

      owners = prefix_owners(name, scopes)
      @unresolved_prefixes << {path: path, line: ref.line, name: ref.name, owners: owners.keys.sort} if owners.any?
      {}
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

    def lexical_constant_owners(path, ref, scope, name)
      return unless name.include?("::")
      prefix, suffix = name.split("::", 2)
      return if suffix.empty?
      owner = "#{scope}::#{prefix}"
      return unless @owners.key?(owner)

      # Once the path head resolves lexically, outer qualified names cannot win.
      owners = included_constant_owners(path, ref, owner, suffix)
      return owners.merge(resolve_owners(path, ref, @owners[owner])) if owners.any?

      @unresolved_prefixes << {path: path, line: ref.line, name: ref.name, owners: @owners[owner].keys.sort}
      Audit.test?(path, layout: @index.layout) ? {} : resolve_owners(path, ref, @owners[owner])
    end

    def included_constant_owners(path, ref, owner, suffix)
      mixins = @mixins.fetch(owner, [])
      return {} unless mixins.one?
      name = resolved_constant_name(mixins.first)
      return {} unless name && @owners.key?("#{name}::#{suffix}")
      resolve_owners(path, ref, @owners["#{name}::#{suffix}"])
    end

    def resolved_constant_name(ref)
      name = ref.name.delete_prefix("::")
      scopes = ref.name.start_with?("::") ? [] : ref.scopes
      scopes.each do |scope|
        qualified = "#{scope}::#{name}"
        return qualified if @owners.key?(qualified)
      end
      name if @owners.key?(name)
    end

    def prefix_owners(name, scopes)
      loop do
        name = name.rpartition("::").first
        return {} if name.empty?
        scopes.each do |scope|
          qualified = "#{scope}::#{name}"
          return @owners[qualified] if @owners.key?(qualified)
        end
        return @owners[name] if @owners.key?(name)
      end
    end

    def resolve_owners(source, ref, owners)
      roots = owners.keys.map { |path| @index.layout.owner(path) }.uniq
      return owners if roots.size <= 1
      if relevant_ambiguity?(source, owners.keys)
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
