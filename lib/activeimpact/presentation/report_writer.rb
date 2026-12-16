# frozen_string_literal: true

require "fileutils"
require "json"
require "uri"
require_relative "../architecture/source_group"
require_relative "../size_check"

module ActiveImpact
  module Presentation
    module Markdown
      TICK = 0x60.chr.freeze

      def markdown(value)
        value.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
          .gsub("|", "&#124;").gsub(TICK, "&#96;").gsub("[", "&#91;").gsub("]", "&#93;").gsub(/[\r\n]/, "&#10;")
      end

      def reference_link(path)
        detail = [::ActiveImpact::Architecture::SourceGroup.for(path, layout: @layout), "reachability.md"].join("/")
        url = detail.split("/").map { |part| URI::DEFAULT_PARSER.escape(part, /[^A-Za-z0-9_.~-]/) }.join("/")
        "[#{markdown(path)}](#{url})"
      end
    end

    class ArchitectureSummary
      include Presentation::Markdown

      def initialize(report, layout: nil)
        @report = report
        @layout = layout
        @group_examples = group_examples
      end

      def render
        architecture = @report[:architecture]
        lines = ["# ActiveImpact", "", "## Architecture overview", ""]
        lines << "#{metric(:indexed_files)} indexed files and #{metric(:physical_lines)} physical lines; method lines are measured separately."
        lines << "Application Ruby: #{category(:application)}; library Ruby: #{category(:library)}."
        lines << "Tests: #{category(:tests)}; specs: #{category(:specs)}; test support: #{category(:test_support)}."
        lines << "Templates: #{category(:templates)}; configuration: #{category(:configuration)}; migrations: #{category(:migrations)}."
        lines.concat(group_table_header)
        architecture[:groups].each { |name, group| lines << group_row(name, group) }
        lines.concat(parent_rows)
        lines.concat(evidence_lines)
        lines.concat(relationship_lines)
        lines.concat(lead_lines)
        lines.join("\n")
      end

      private

      def group_table_header
        ["", "| Source group | Files | Physical lines | Ruby lines | Template lines | Ruby methods | Methods over #{SizeCheck::METHOD_LIMIT} body lines | Max decisions | Static groups in/out | Dynamic groups in/out | Test files in/out |",
          "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"]
      end

      def group_row(name, group)
        cells = [name, group[:files], group[:physical_lines], group[:ruby_lines], group[:template_lines],
          group[:methods], group[:long_methods], group[:max_decisions],
          "#{group[:incoming_static_groups].size}/#{group[:outgoing_static_groups].size}",
          "#{group[:incoming_dynamic_groups].size}/#{group[:outgoing_dynamic_groups].size}",
          "#{group[:test_incoming_files]}/#{group[:test_outgoing_files]}"]
        "| #{cells.map { |value| markdown(value) }.join(" | ")} |"
      end

      def parent_rows
        parents = @report[:architecture][:parent_totals]
        return [] if parents.empty?
        ["", "Parent totals (files belong to one parent at each level):",
          *parents.map { |name, totals| "- #{Presentation::Markdown::TICK}#{markdown(name)}#{Presentation::Markdown::TICK} · #{totals[:files]} files · #{totals[:physical_lines]} physical lines" },
          "Project totals count each indexed file once."]
      end

      def evidence_lines
        reachability = @report[:architecture][:reachability]
        duplicates = @report[:architecture][:duplicates][:groups]
        lines = ["", "### Evidence to review",
          "- Reachable #{reachability[:reachable]}, dynamic only #{reachability[:dynamic_only]}, spec only #{reachability[:spec_only]}, without references #{reachability[:without_references]}.",
          "- Repeated method body groups: #{duplicates}."]
        lines << "- Examples are listed in [Repeated method bodies](#repeated-method-bodies)." if duplicates.positive?
        lines.concat(reachability_examples)
        lines
      end

      def reachability_examples
        rows = @report[:files].select { |file| file[:classification] == :no_reference_in_scope }.sort_by { |file| file[:path] }.first(2)
        rows.map { |file| "- No-reference investigation: #{reference_link(file[:path])}." }
      end

      def relationship_lines
        rows = @report[:architecture][:relationships]
        return [] if rows.empty?
        ["", "### Cross-group relationships", *rows.map { |row| relationship_line(row) }]
      end

      def relationship_line(row)
        key = row.values_at(:from, :to, :evidence)
        source = @group_examples[key]
        example = source ? " (example: #{reference_link(source)})" : ""
        "- #{row[:evidence]} · #{Presentation::Markdown::TICK}#{markdown(row[:from])}#{Presentation::Markdown::TICK} → #{Presentation::Markdown::TICK}#{markdown(row[:to])}#{Presentation::Markdown::TICK}#{example}"
      end

      def group_examples
        @report[:edges].sort_by { |edge| [edge[:source], edge[:line] || 0, edge[:target]] }
          .each_with_object({}) do |edge, examples|
            next if ::ActiveImpact::Architecture::SourceGroup.test?(edge[:source], layout: @layout) ||
              ::ActiveImpact::Architecture::SourceGroup.test?(edge[:target], layout: @layout)
            from = ::ActiveImpact::Architecture::SourceGroup.for(edge[:source], layout: @layout)
            to = ::ActiveImpact::Architecture::SourceGroup.for(edge[:target], layout: @layout)
            next if from == to
            evidence = (edge[:kind] == :dynamic) ? :dynamic : :static
            examples[[from, to, evidence]] ||= edge[:source]
          end
      end

      def metric(name)
        @report[:architecture][:totals][name]
      end

      def category(name)
        value = metric(name)
        "#{value[:files]} files / #{value[:physical_lines]} lines"
      end

      def lead_lines
        leads = @report[:architecture][:review_leads]
        return [] if leads.empty?
        ["", "### Review leads", *leads.map { |lead| "- #{Presentation::Markdown::TICK}#{markdown(lead[:location])}#{Presentation::Markdown::TICK} · #{lead[:reason]} (#{lead[:metric]}: #{lead[:value]})" }]
      end
    end

    class ArchitectureComparisonSummary
      include Presentation::Markdown

      def initialize(report)
        @report = report
      end

      def render
        comparison = @report[:comparison]
        return unless comparison
        groups = comparison[:groups].select { |_name, row| row[:changed] }
        lines = ["## Architecture change", "", "Discovery confidence: #{comparison[:confidence]}."]
        lines.concat(comparison_total_lines(comparison[:totals]))
        lines.concat(comparison_warning_lines(comparison[:warnings]))
        reachability = reachability_lines(comparison.fetch(:reachability, {}))
        lines.concat(reachability)
        lines.concat(groups.map { |name, row| comparison_group_line(name, row) })
        lines.concat(comparison_relationship_lines(comparison[:relationships]))
        unchanged = groups.empty? && comparison[:relationships].values.all?(&:empty?) && reachability.empty?
        lines << "No structural metric or relationship changed." if unchanged
        lines << "Analyzer version changed; shared metric definitions remain compatible." if comparison[:analyzer_version_changed]
        append_incomplete_scope(lines, comparison) unless comparison[:complete]
        lines.join("\n")
      end

      private

      def append_incomplete_scope(lines, comparison)
        lines << "Lower counts are not evidence of improvement because one or both snapshots are incomplete."
        scope = comparison[:incomplete_scope]
        lines << "Current incomplete files: #{scope[:current_files].map { |path| markdown(path) }.join(", ")}" if scope[:current_files].any?
        lines << "Baseline incomplete locations are not stored in the compact snapshot." if scope[:baseline_incomplete]
      end

      def comparison_group_line(name, row)
        metrics = row[:metrics]
        line = "- #{Presentation::Markdown::TICK}#{markdown(name)}#{Presentation::Markdown::TICK} · #{row[:status]} · files #{comparison_value(metrics[:files])} · physical lines #{comparison_value(metrics[:physical_lines])} · Ruby lines #{comparison_value(metrics[:ruby_lines])} · template lines #{comparison_value(metrics[:template_lines])} · methods #{comparison_value(metrics[:methods])} · long methods #{comparison_value(metrics[:long_methods])} · max decisions #{comparison_value(metrics[:max_decisions])}"
        line = add_method(line, row[:current_max_method], "current") if row[:current_max_method]
        if row[:baseline_max_method] && row[:baseline_max_method] != row[:current_max_method]
          line = add_method(line, row[:baseline_max_method], "previous")
        end
        line
      end

      def comparison_warning_lines(warnings)
        changes = warnings.select { |_kind, value| value[:delta] != 0 }
        return [] if changes.empty?
        ["Warning counts changed: #{changes.map { |kind, value| "#{markdown(kind)} #{value[:before]} → #{value[:after]} (#{value[:delta]})" }.join("; ")}."]
      end

      def reachability_lines(changes)
        changes.filter_map do |kind, change|
          "- Reachability, #{kind.to_s.tr("_", " ")} files: #{comparison_value(change)}." if change[:delta]&.nonzero?
        end
      end

      def comparison_total_lines(totals)
        application, library, tests, specs, test_support = totals.values_at(:application, :library, :tests, :specs, :test_support)
        ["Project totals changed: #{comparison_value(totals[:indexed_files])} indexed files, " \
          "#{comparison_value(totals[:physical_lines])} physical lines, #{comparison_value(totals[:methods])} methods, " \
          "#{comparison_value(totals[:long_methods])} long methods.",
          "Application Ruby lines #{comparison_value(application[:physical_lines])}; " \
          "library Ruby lines #{comparison_value(library[:physical_lines])}; test files " \
          "#{comparison_value(tests[:files])}, spec files #{comparison_value(specs[:files])}, " \
          "support files #{comparison_value(test_support[:files])} and test lines #{comparison_value(tests[:physical_lines])}."]
      end

      def add_method(line, method, label)
        "#{line} · #{label} maximum #{Presentation::Markdown::TICK}#{markdown("#{method[:path]}:#{method[:line]}")}#{Presentation::Markdown::TICK} (#{markdown(method[:name])})"
      end

      def comparison_value(change)
        return "no baseline" if change[:delta].nil?
        percent = change[:percent] ? " (#{"+" if change[:percent].positive?}#{change[:percent]}%)" : ""
        "#{change[:before]} → #{change[:after]} (#{"+" if change[:delta].positive?}#{change[:delta]}#{percent})"
      end

      def comparison_relationship_lines(relationships)
        additions = relationships[:added].map do |row|
          "- New #{row[:evidence]} relationship #{Presentation::Markdown::TICK}#{markdown(row[:from])}#{Presentation::Markdown::TICK} → #{Presentation::Markdown::TICK}#{markdown(row[:to])}#{Presentation::Markdown::TICK}; example #{Presentation::Markdown::TICK}#{markdown(row[:current_example] || "unavailable")}#{Presentation::Markdown::TICK}."
        end
        removals = relationships[:removed].map do |row|
          "- Removed #{row[:evidence]} relationship #{Presentation::Markdown::TICK}#{markdown(row[:from])}#{Presentation::Markdown::TICK} → #{Presentation::Markdown::TICK}#{markdown(row[:to])}#{Presentation::Markdown::TICK}."
        end
        additions + removals
      end
    end

    class ReportSummary
      include Presentation::Markdown

      def initialize(report, layout: nil)
        @report = report
        @architecture = ArchitectureSummary.new(report, layout: layout)
      end

      def render
        sections = [@architecture.render, ArchitectureComparisonSummary.new(@report).render,
          classifications, scope, warning_section, duplicate_section]
        sections.compact.join("\n\n") + "\n"
      end

      private

      def classifications
        counts = @report[:files].map { |file| file[:classification] }.tally
        ["## File classifications", "", *counts.sort.map { |kind, count| "- #{kind} (#{count})" }].join("\n")
      end

      def scope
        layout = @report[:layout] || {roots: ["."], omissions: []}
        ["## Scope and limitations", "", "Project roots: #{layout[:roots].join(", ")}.",
          *layout[:omissions], *@report[:limitations]].join("\n")
      end

      def warning_section
        return if @report[:warnings].empty?
        ["## Discovery warnings", "", *@report[:warnings].map { |warning| markdown(warning) }].join("\n")
      end

      def duplicate_section
        return if @report[:duplicates].empty?
        ["## Repeated method bodies", "", *@report[:duplicates].map { |locations| "- #{locations.map { |path| @architecture.reference_link(path) }.join(", ")}" }].join("\n")
      end
    end

    class ReportWriter
      include Presentation::Markdown

      def initialize(report, layout: nil)
        @report = report
        @layout = layout
        @incoming = report[:edges].group_by { |edge| edge[:target] }
      end

      def write(directory)
        FileUtils.mkdir_p(File.dirname(directory))
        Dir.mkdir(directory)
        write_summary(directory)
        write_group_reports(directory)
      end

      private

      def write_summary(directory)
        File.write(File.join(directory, "audit.json"), JSON.pretty_generate(@report) + "\n")
        File.write(File.join(directory, "architecture.json"), JSON.generate(@report[:architecture]) + "\n")
        File.write(File.join(directory, "summary.md"), ReportSummary.new(@report, layout: @layout).render)
      end

      def write_group_reports(directory)
        @report[:files].group_by do |file|
          ::ActiveImpact::Architecture::SourceGroup.for(file[:path], layout: @layout)
        end.each do |name, files|
          folder = File.join(directory, name)
          FileUtils.mkdir_p(folder)
          write_inventory(folder, files)
          write_usage(folder, files)
          write_structure(folder, files)
          write_reachability(folder, files)
        end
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
            file[:effects].join(", "), file[:production_caller_files], file[:production_dependency_files],
            file[:test_reference_files], file[:classification]]
        end
        tsv(File.join(folder, "inventory.tsv"), %w[path lines constants methods effects production_caller_files production_dependency_files test_reference_files classification], rows)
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
          tick = Presentation::Markdown::TICK
          io.puts "# Methods by decision count", "", "| Method | Body lines | Decisions | Location |", "| --- | ---: | ---: | --- |"
          methods.sort_by { |method| [-method[:decisions], -method[:lines], method[:path], method[:line]] }.each do |method|
            name = markdown(method[:name])
            location = markdown("#{method[:path]}:#{method[:line]}")
            io.puts "| #{tick}#{name}#{tick} | #{method[:lines]} | #{method[:decisions]} | #{tick}#{location}#{tick} |"
          end
        end
      end

      def write_reachability(folder, files)
        File.open(File.join(folder, "reachability.md"), "w") do |io|
          io.puts "# Reference evidence", "", *@report[:limitations], ""
          files.group_by { |file| file[:classification] }.each do |kind, rows|
            io.puts "## #{kind}", ""
            rows.each do |row|
              path = markdown(row[:path])
              io.puts "- #{Presentation::Markdown::TICK}#{path}#{Presentation::Markdown::TICK} (#{@incoming.fetch(row[:path], []).size} references)"
            end
            io.puts
          end
        end
      end
    end
  end
end
