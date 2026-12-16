# frozen_string_literal: true

require "yaml"
require "digest"
require_relative "project_files"

module ActiveImpact
  class Policy
    DEFAULT_PATH = ".activeimpact.yml"
    DEFAULT_LIMITS = {method_limit: 15, type_limit: 150}.freeze
    ROOT_CONTAINERS = %w[components engines packages packs].freeze
    MAX_BYTES = 16_384
    MAX_LIMIT = 1_000
    MAX_ROOTS = 128
    LIMIT_FIELDS = {"method" => :method_limit, "type" => :type_limit}.freeze
    private_constant :DEFAULT_PATH, :DEFAULT_LIMITS, :ROOT_CONTAINERS, :MAX_BYTES, :MAX_LIMIT, :MAX_ROOTS, :LIMIT_FIELDS

    attr_reader :limits, :previous_limits, :uncertain_references, :configured_roots, :path, :source_digest, :source_present

    def initialize(changes, path: nil, trusted: false)
      @path, explicit = policy_path(path)
      current_source = trusted_working_file(changes.root, @path, trusted)
      changed = changes.respond_to?(:paths) && changes.paths.include?(@path)
      trusted_source = (trusted || changed) ? baseline_policy(changes) : current_source
      @previous_limits = parse(trusted_source).first
      source = trusted ? trusted_source : current_source
      raise ArgumentError, "Selected policy file is missing" if explicit && !source
      @source_present = !source.nil?
      @source_digest = Digest::SHA256.hexdigest(source || "default ActiveImpact policy v1")
      @limits, @uncertain_references, = parse(source)
      @configured_roots = [current_source, trusted_source].compact.flat_map { |item| parse(item).last }.uniq.sort
      changes.layout(configured_roots: configured_roots) if changes.respond_to?(:layout)
    end

    def effective_limits(overrides, trusted: false)
      return limits.merge(overrides) unless trusted
      limits.merge(overrides) { |_key, policy, override| [policy, override].min }
    end

    def previous_effective_limits(overrides, trusted: false)
      return previous_limits.merge(overrides) unless trusted
      previous_limits.merge(overrides) { |_key, policy, override| [policy, override].min }
    end

    def self.safe_yaml_document(source)
      utf8 = source.dup.force_encoding(Encoding::UTF_8)
      raise ArgumentError, "ActiveImpact policy YAML must be UTF-8" unless utf8.valid_encoding?
      stream = Psych.parse_stream(utf8)
      raise ArgumentError, "ActiveImpact policy YAML must contain one document" unless stream.children.one?
      validate_yaml_nodes(stream)
      YAML.safe_load(utf8, permitted_classes: [], permitted_symbols: [], aliases: false)
    rescue ArgumentError, Psych::Exception
      raise ArgumentError, "Invalid or unsafe ActiveImpact policy YAML"
    end

    def self.validate_yaml_nodes(root)
      pending = [[root, 0]]
      until pending.empty?
        node, depth = pending.pop
        raise ArgumentError, "ActiveImpact policy YAML is nested too deeply" if depth > 16
        raise ArgumentError, "ActiveImpact policy YAML aliases are not allowed" if node.is_a?(Psych::Nodes::Alias)
        validate_yaml_mapping(node) if node.is_a?(Psych::Nodes::Mapping)
        node.children&.each { |child| pending << [child, depth + 1] }
      end
    end

    def self.validate_yaml_mapping(node)
      keys = node.children.each_slice(2).map(&:first)
      strings = keys.map do |key|
        raise ArgumentError, "ActiveImpact policy YAML mapping keys must be strings" unless key.is_a?(Psych::Nodes::Scalar)
        key.value
      end
      raise ArgumentError, "ActiveImpact policy YAML has a duplicate key" unless strings.uniq == strings
    end
    private_class_method :validate_yaml_nodes, :validate_yaml_mapping

    private

    def policy_path(path)
      explicit = !path.nil?
      path ||= DEFAULT_PATH
      safe = path.is_a?(String) && !path.empty? && !path.match?(/[[:cntrl:]\\]/) &&
        !path.start_with?("/") && path.split("/").none? { |part| part.empty? || %w[. ..].include?(part) } &&
        !path.split("/").include?(".git") && !path.match?(/\A[A-Za-z]:/)
      raise ArgumentError, "Policy path must be a safe repository-relative file path" unless safe
      [path, explicit]
    end

    def working_file(root, path)
      file = File.join(root, path)
      return unless File.exist?(file) || File.symlink?(file)
      raise ArgumentError, "Policy must be a regular file inside the repository" unless ProjectFiles.file?(root, path)
      File.open(file, "rb") { |source| source.read(MAX_BYTES + 1) }
    rescue Errno::EACCES, Errno::ELOOP, Errno::ENOTDIR
      raise ArgumentError, "Policy must be a readable regular file inside the repository"
    end

    def trusted_working_file(root, path, trusted)
      working_file(root, path)
    rescue ArgumentError
      raise unless trusted
      nil
    end

    def baseline_policy(changes)
      return unless changes.respond_to?(:baseline_policy)
      changes.baseline_policy(@path, max_bytes: MAX_BYTES)
    end

    def parse(source)
      return [DEFAULT_LIMITS, "advisory", []] unless source
      raise ArgumentError, "ActiveImpact policy exceeds #{MAX_BYTES} bytes" if source.bytesize > MAX_BYTES
      data = self.class.safe_yaml_document(source)
      validate_document(data)
    end

    def validate_document(data)
      invalid("top-level fields") unless data.is_a?(Hash) && data.keys.all? { |key| key.is_a?(String) }
      invalid("unknown top-level field") unless (data.keys - %w[version limits uncertain_references project_roots]).empty?
      invalid("version") unless data["version"].instance_of?(Integer) && data["version"] == 1
      limits = data.fetch("limits", {})
      invalid("limits") unless limits.is_a?(Hash) && limits.keys.all? { |key| key.is_a?(String) }
      invalid("unknown limits field") unless (limits.keys - LIMIT_FIELDS.keys).empty?
      parsed = DEFAULT_LIMITS.merge(limits.to_h { |key, value| [LIMIT_FIELDS.fetch(key), limit(value)] })
      uncertainty = data.fetch("uncertain_references", "advisory")
      invalid("uncertain_references must be advisory") unless uncertainty == "advisory"
      [parsed.freeze, uncertainty, project_roots(data.fetch("project_roots", []))]
    end

    def project_roots(roots)
      invalid("project_roots") unless roots.is_a?(Array) && roots.size <= MAX_ROOTS
      roots.each do |root|
        parts = root.split("/", -1) if root.is_a?(String)
        safe = parts && !root.match?(/[[:cntrl:]\\]/) && !parts.empty? && parts.size <= 4 && parts.none? do |part|
          part.empty? || %w[. ..].include?(part) || part.start_with?(".") ||
            %w[vendor tmp log coverage node_modules dist build fixtures].include?(part)
        end
        safe &&= !(parts.size == 1 && ROOT_CONTAINERS.include?(parts.first)) if parts
        invalid("project_roots must contain safe, repository-relative roots") unless safe
      end
      roots.uniq.freeze
    end

    def limit(value)
      invalid("limits values must be integers from 1 to 1000") unless value.instance_of?(Integer) && value.between?(1, MAX_LIMIT)
      value
    end

    def invalid(field)
      raise ArgumentError, "Invalid ActiveImpact policy: #{field}"
    end
  end
end
