# frozen_string_literal: true

require "prism"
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
    parsed = Prism.parse(source, filepath: path)
    raise ArgumentError, "#{path}: #{parsed.errors.first.message}" unless parsed.success?

    counts = definition_counts(parsed.value)
    FileStats.new(path, source.each_line.count, counts[:class_node], counts[:module_node], counts[:def_node])
  end

  def self.definition_counts(root)
    counts = Hash.new(0)
    pending = [root]
    while (node = pending.pop)
      counts[node.type] += 1
      node.each_child_node { |child| pending << child }
    end
    counts
  end
  private_class_method :inventory, :definition_counts
end
