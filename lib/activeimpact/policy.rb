# frozen_string_literal: true

require "yaml"
require "digest"
require_relative "project_files"

module ActiveImpact
  class Policy
    DEFAULT_PATH = ".activeimpact.yml"
    DEFAULT_LIMITS = {method_limit: 15, type_limit: 150}.freeze
    MAX_BYTES = 16_384
    MAX_LIMIT = 1_000
    LIMIT_FIELDS = {"method" => :method_limit, "type" => :type_limit}.freeze
    private_constant :DEFAULT_PATH, :DEFAULT_LIMITS, :MAX_BYTES, :MAX_LIMIT, :LIMIT_FIELDS

    attr_reader :limits, :uncertain_references, :path, :source_digest, :source_present

    def initialize(changes, path: nil, trusted: false)
      @path, explicit = policy_path(path)
      source = trusted ? changes.baseline_policy(@path, max_bytes: MAX_BYTES) : working_file(changes.root, @path)
      raise ArgumentError, "Selected policy file is missing" if explicit && !source
      @source_present = !source.nil?
      @source_digest = Digest::SHA256.hexdigest(source || "default ActiveImpact policy v1")
      @limits, @uncertain_references = parse(source)
    end

    def effective_limits(overrides, trusted: false)
      return limits.merge(overrides) unless trusted
      limits.merge(overrides) { |_key, policy, override| [policy, override].min }
    end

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

    def parse(source)
      return [DEFAULT_LIMITS, "advisory"] unless source
      raise ArgumentError, "ActiveImpact policy exceeds #{MAX_BYTES} bytes" if source.bytesize > MAX_BYTES
      data = safe_document(source)
      validate_document(data)
    end

    def safe_document(source)
      utf8 = source.dup.force_encoding(Encoding::UTF_8)
      raise ArgumentError, "ActiveImpact policy must be UTF-8 YAML" unless utf8.valid_encoding?
      stream = Psych.parse_stream(utf8)
      raise ArgumentError, "ActiveImpact policy must contain one YAML document" unless stream.children.one?
      validate_nodes(stream)
      YAML.safe_load(utf8, permitted_classes: [], permitted_symbols: [], aliases: false)
    rescue Psych::Exception
      raise ArgumentError, "Invalid or unsafe ActiveImpact policy YAML"
    end

    def validate_nodes(root)
      pending = [[root, 0]]
      until pending.empty?
        node, depth = pending.pop
        raise ArgumentError, "ActiveImpact policy YAML is nested too deeply" if depth > 16
        raise ArgumentError, "ActiveImpact policy YAML aliases are not allowed" if node.is_a?(Psych::Nodes::Alias)
        validate_mapping(node) if node.is_a?(Psych::Nodes::Mapping)
        node.children&.each { |child| pending << [child, depth + 1] }
      end
    end

    def validate_mapping(node)
      keys = node.children.each_slice(2).map(&:first)
      strings = keys.map do |key|
        raise ArgumentError, "ActiveImpact policy mapping keys must be strings" unless key.is_a?(Psych::Nodes::Scalar)
        key.value
      end
      raise ArgumentError, "ActiveImpact policy has a duplicate key" unless strings.uniq == strings
    end

    def validate_document(data)
      invalid("top-level fields") unless data.is_a?(Hash) && data.keys.all? { |key| key.is_a?(String) }
      invalid("unknown top-level field") unless (data.keys - %w[version limits uncertain_references]).empty?
      invalid("version") unless data["version"].instance_of?(Integer) && data["version"] == 1
      limits = data.fetch("limits", {})
      invalid("limits") unless limits.is_a?(Hash) && limits.keys.all? { |key| key.is_a?(String) }
      invalid("unknown limits field") unless (limits.keys - LIMIT_FIELDS.keys).empty?
      parsed = DEFAULT_LIMITS.merge(limits.to_h { |key, value| [LIMIT_FIELDS.fetch(key), limit(value)] })
      uncertainty = data.fetch("uncertain_references", "advisory")
      invalid("uncertain_references must be advisory") unless uncertainty == "advisory"
      [parsed.freeze, uncertainty]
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
