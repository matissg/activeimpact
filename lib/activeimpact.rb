# frozen_string_literal: true

require "prism"
require_relative "activeimpact/definitions"
require_relative "activeimpact/version"

module ActiveImpact
  FileStats = Data.define(:path, :lines, :class_count, :module_count, :method_count)

  def self.scan(path)
    files = if File.directory?(path)
      Dir.glob("**/*.rb", base: path).map { |file| File.join(path, file) }
    elsif File.file?(path) && File.extname(path) == ".rb"
      [path]
    else
      raise ArgumentError, "Expected a Ruby file or directory: #{path}"
    end

    files.map { |file| inventory(file) }.sort_by { |row| [-row.lines, row.path] }
  end

  def self.inventory(path)
    source = File.binread(path)
    counts = Definitions.new(source, path).entries.map(&:kind).tally
    FileStats.new(path, source.each_line.count, counts.fetch(:class, 0), counts.fetch(:module, 0), counts.fetch(:method, 0))
  end
  private_class_method :inventory
end
