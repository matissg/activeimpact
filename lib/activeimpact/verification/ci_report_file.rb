# frozen_string_literal: true

require "json"
require_relative "host_evidence"

module ActiveImpact
  class Verification::CiReportFile
    MAX_BYTES = 5 * 1024 * 1024
    MAX_TOTAL_BYTES = 20 * 1024 * 1024
    MAX_ARTIFACTS = 32
    MAX_ITEMS = 20_000
    MAX_DEPTH = 24

    class UniqueObject < Hash
      def []=(key, value)
        raise ArgumentError if key?(key)
        super
      end
    end

    def initialize(path)
      raise ArgumentError unless path.is_a?(String) && path.bytesize <= 1_024
      expanded = File.expand_path(path)
      @root = File.realpath(File.dirname(expanded))
      @path = File.join(@root, File.basename(expanded))
      raise ArgumentError if File.lstat(@path).symlink?
      @read_paths, @artifacts, @read_bytes = Set.new([@path]), {}, 0
    end

    def manifest
      data = read(@path)
      raise ArgumentError unless data.valid_encoding? && data.encoding == Encoding::UTF_8
      self.class.parse_json(data)
    end

    def self.parse_json(source)
      raise ArgumentError unless source.valid_encoding? && source.encoding == Encoding::UTF_8
      parsed = JSON.parse(source, object_class: UniqueObject, max_nesting: MAX_DEPTH)
      validate_tree(parsed, 0)
      parsed
    end

    def artifact(relative)
      raise ArgumentError unless relative.is_a?(String) && relative.bytesize <= 240
      parts = relative.split("/", -1)
      raise ArgumentError if relative.empty? || relative.start_with?("/") || parts.any? { |part| part.empty? || %w[. ..].include?(part) }
      path = @root
      parts.each do |part|
        path = File.join(path, part)
        raise ArgumentError if File.lstat(path).symlink?
      end
      @artifacts[relative] ||= begin
        raise ArgumentError if @artifacts.size >= MAX_ARTIFACTS
        read(path)
      end
    end

    private

    def read(path)
      raise ArgumentError unless File.const_defined?(:NOFOLLOW)
      flags = File::RDONLY | File::NOFOLLOW
      File.open(path, flags) do |file|
        before = file.stat
        raise ArgumentError unless before.file? && before.size <= MAX_BYTES
        raise ArgumentError if !@read_paths.include?(path) && @read_paths.size > MAX_ARTIFACTS
        raise ArgumentError if @read_bytes + before.size > MAX_TOTAL_BYTES
        data = file.read(MAX_BYTES + 1)
        raise ArgumentError unless stable?(before, file.stat) && stable?(before, File.lstat(path)) && data.bytesize <= MAX_BYTES
        @read_paths << path
        @read_bytes += data.bytesize
        data.force_encoding(Encoding::UTF_8)
      end
    end

    def stable?(left, right)
      [left.dev, left.ino, left.size, left.mtime, left.ctime] == [right.dev, right.ino, right.size, right.mtime, right.ctime]
    end

    def self.validate_tree(value, depth)
      raise ArgumentError if depth > MAX_DEPTH
      case value
      when Hash then validate_hash(value, depth)
      when Array
        raise ArgumentError if value.size > MAX_ITEMS
        value.each { |item| validate_tree(item, depth + 1) }
      when String then raise ArgumentError if value.bytesize > 4_096 || !value.valid_encoding?
      when Integer then raise ArgumentError if value.abs > 2**53
      when Float then raise ArgumentError unless value.finite?
      end
    end

    def self.validate_hash(value, depth)
      raise ArgumentError if value.size > MAX_ITEMS
      value.each { |key, item|
        raise ArgumentError if key.bytesize > 128
        validate_tree(item, depth + 1)
      }
    end
    private_class_method :validate_tree, :validate_hash
  end
end
