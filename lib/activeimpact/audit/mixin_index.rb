# frozen_string_literal: true

module ActiveImpact
  class Audit::MixinIndex
    Entry = Data.define(:name, :path, :lookup)
    Candidates = Data.define(:providers, :constants, :possible, :uncertain, :pending)
    EMPTY = [].freeze
    NONE = Candidates.new({}.freeze, {}.freeze, false, false, false)
    private_constant :Entry, :Candidates, :EMPTY, :NONE

    def initialize(index, owners)
      @namespaces, @owners = index.namespaces, owners
      @entries = Hash.new { |hash, owner| hash[owner] = [] }
      index.references.each do |path, refs|
        next if Audit.test?(path, layout: index.layout)
        refs.each do |ref|
          next unless ref.kind == :include && ref.lookup
          @entries[ref.lookup.owner] << Entry.new(yield(ref), path, ref.lookup)
        end
      end
    end

    def candidates(path, ref, owner, suffix)
      entries = @entries.fetch(owner, EMPTY)
      return NONE if entries.empty?

      context = ref.lookup if ref.lookup&.owner == owner
      entries = entries.reject { |entry| after_eager_read?(entry, path, context) } if context&.phase == :eager
      head = suffix.partition("::").first
      local = @namespaces.fetch("#{owner}::#{head}", nil) if owner.is_a?(String)
      return Candidates.new(local, {}, false, false, false) if local

      possible = entries.any? { |entry| possible_head?(entry.name, head, suffix) }
      uncertain = entries.any? { |entry| uncertain_order?(entry, path, context) }
      pending = context&.phase == :deferred && entries.any? { |entry| !included_before?(entry, path, context) }
      providers, constants = candidate_paths(entries, head, suffix)
      Candidates.new(providers, constants, possible, uncertain, pending)
    end

    private

    def after_eager_read?(entry, path, context)
      same_guard?(entry, path, context) && entry.lookup.phase == :eager && entry.lookup.offset > context.offset
    end

    def uncertain_order?(entry, path, context)
      entry.lookup.phase == :uncertain || context&.phase == :uncertain ||
        (entry.lookup.guard && !same_guard?(entry, path, context)) ||
        (context&.phase == :eager && !included_before?(entry, path, context))
    end

    def included_before?(entry, path, context)
      entry.path == path && entry.lookup.offset <= context.offset
    end

    def same_guard?(entry, path, context)
      entry.path == path && context && entry.lookup.guard == context.guard
    end

    def possible_head?(name, head, suffix)
      qualified_head = "#{name}::#{head}"
      @namespaces.key?(qualified_head) || @owners.key?(qualified_head) || @owners.key?("#{name}::#{suffix}")
    end

    def candidate_paths(entries, head, suffix)
      return [possible_paths(entries, head, suffix), {}] unless entries.one?

      name = entries.first.name
      constants = @owners.fetch("#{name}::#{suffix}", {})
      providers = indexed_paths(name)
      providers.merge!(indexed_paths("#{name}::#{head}")) if constants.empty?
      [providers, constants]
    end

    def possible_paths(entries, head, suffix)
      entries.each_with_object({}) do |entry, paths|
        name = entry.name
        paths.merge!(indexed_paths(name))
        paths.merge!(indexed_paths("#{name}::#{head}"))
        paths.merge!(@owners.fetch("#{name}::#{suffix}", {}))
      end
    end

    def indexed_paths(name)
      @namespaces.fetch(name, {}).merge(@owners.fetch(name, {}))
    end
  end
end
