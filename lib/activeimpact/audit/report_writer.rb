# frozen_string_literal: true

require "fileutils"
require "json"

module ActiveImpact
  class Audit
    class ReportWriter
      def initialize(report)
        @report = report
        @incoming = report[:edges].group_by { |edge| edge[:target] }
      end

      def write(directory)
        FileUtils.mkdir_p(File.dirname(directory))
        Dir.mkdir(directory)
        File.write(File.join(directory, "audit.json"), JSON.pretty_generate(@report) + "\n")
        File.write(File.join(directory, "summary.md"), summary)
        @report[:files].group_by { |file| group(file[:path]) }.each do |name, files|
          folder = File.join(directory, name)
          FileUtils.mkdir_p(folder)
          write_inventory(folder, files)
          write_usage(folder, files)
          write_structure(folder, files)
          write_reachability(folder, files)
        end
      end

      private

      def group(path)
        case path
        when %r{\Aapp/interactions/([^/]+)/} then "app/interactions/#{$1}"
        when %r{\Aapp/([^/]+)/} then "app/#{$1}"
        else path.split("/").first
        end
      end

      def summary
        files = @report[:files]
        counts = files.map { |file| file[:classification] }.tally
        lines = ["# ActiveImpact", "", "#{files.size} files and #{@report[:edges].size} references.", ""]
        counts.sort.each { |kind, count| lines << "- #{kind} (#{count})" }
        lines.push("", "## Scope and limitations", "", *@report[:limitations])
        lines.push("", "## Discovery warnings", "", *@report[:warnings]) if @report[:warnings].any?
        if @report[:duplicates].any?
          lines.push("", "## Repeated method bodies", "")
          @report[:duplicates].each { |locations| lines << "- #{locations.join(", ")}" }
        end
        lines.join("\n") + "\n"
      end

      def tsv(path, headers, rows)
        File.open(path, "w") do |io|
          io.puts headers.join("\t")
          rows.each { |row| io.puts row.map { |value| value.to_s.gsub(/[\r\n\t]/, " ") }.join("\t") }
        end
      end

      def write_inventory(folder, files)
        rows = files.map do |file|
          [file[:path], file[:lines], file[:constants].join(", "), file[:methods].size,
            file[:effects].join(", "), file[:classification]]
        end
        tsv(File.join(folder, "inventory.tsv"), %w[path lines constants methods effects classification], rows)
      end

      def write_usage(folder, files)
        rows = files.flat_map do |file|
          @incoming.fetch(file[:path], []).map do |edge|
            edge.values_at(:target, :source, :line, :kind, :detail)
          end
        end
        tsv(File.join(folder, "usage.tsv"), %w[target source line kind detail], rows)
      end

      def write_structure(folder, files)
        methods = files.flat_map do |file|
          file[:methods].map { |method| method.merge(path: file[:path]) }
        end
        File.open(File.join(folder, "structural.md"), "w") do |io|
          io.puts "# Methods by decision count", "", "| Method | Body lines | Decisions | Location |", "| --- | ---: | ---: | --- |"
          methods.sort_by { |m| [-m[:decisions], -m[:lines], m[:path], m[:line]] }.each do |m|
            io.puts "| `#{m[:name]}` | #{m[:lines]} | #{m[:decisions]} | `#{m[:path]}:#{m[:line]}` |"
          end
        end
      end

      def write_reachability(folder, files)
        File.open(File.join(folder, "reachability.md"), "w") do |io|
          io.puts "# Reference evidence", "", *@report[:limitations], ""
          files.group_by { |file| file[:classification] }.each do |kind, rows|
            io.puts "## #{kind}", ""
            rows.each { |row| io.puts "- `#{row[:path]}` (#{@incoming.fetch(row[:path], []).size} references)" }
            io.puts
          end
        end
      end
    end
  end
end
