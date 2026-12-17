# frozen_string_literal: true

module ActiveImpact
  class Audit
    class Index
      SOURCE_DIRECTORIES = %w[app lib config db spec test].freeze
      EXCLUDED = %w[app/assets/ app/javascript/ spec/fixtures/ test/fixtures/].freeze
      private_constant :SOURCE_DIRECTORIES

      attr_reader :root, :layout, :files, :references, :warning_details, :duplicates, :definitions,
        :duplicate_fingerprints, :previous_references, :previous_fingerprints, :namespaces

      def initialize(root, definition_paths: [], layout: nil)
        @root = File.realpath(root)
        raise ArgumentError, "Expected a project directory" unless File.directory?(@root)
        @layout = layout || ProjectLayout.new(@root)
        @definition_paths = definition_paths.to_h { |path| [path, true] }
        @files = {}
        @references = {}
        @definitions = {}
        @namespaces = Hash.new { |hash, name| hash[name] = {} }
        @previous_references = {}
        @previous_fingerprints = {}
        @warning_details = []
        @bodies = Hash.new { |hash, key| hash[key] = [] }
        @layout.omissions.each { |message| warn(path: ".", kind: :layout_omission, message: message) }
        source_paths.each { |path| index(path) }
        retain_duplicates
      end

      def warnings
        warning_details.map(&:to_s)
      end

      def warn(path:, kind:, message:, line: nil)
        warning_details << Diagnostic.new(path, line, kind, message)
      end

      def previous_definitions
        @previous_definitions ||= {}
      end

      def previous_constants(sources)
        return @previous_constants if @previous_constants
        historical = Hash.new { |hash, name| hash[name] = [] }
        sources.each { |path, source| record_previous(path, source, historical) }
        @previous_constants = historical
      end

      private

      def retain_duplicates
        @duplicate_fingerprints = @bodies.select { |_fingerprint, locations| locations.size > 1 }
        @duplicates = @duplicate_fingerprints.values
        @bodies.clear
      end

      def record_previous(path, source, historical)
        facts = RubyFacts.new(source, path, layout: layout)
        previous_definitions[path] = facts.entries
        previous_references[path] = facts.references
        previous_fingerprints[path] = facts.fingerprints.values.tally unless Audit.test?(path, layout: layout)
        facts.constants.each { |name| historical[name] << path }
        record_namespaces(path, facts)
      rescue ArgumentError => error
        previous_definitions[path] = error
        previous_references[path] = nil
        previous_fingerprints[path] = nil
        warn(path: path, kind: :baseline_parse, message: "Baseline #{error.message}")
      end

      def source_paths
        paths = layout.roots.flat_map { |project| project_source_paths(project) }
        paths.sort
      end

      def project_source_paths(project)
        paths = SOURCE_DIRECTORIES.flat_map do |dir|
          base = (project == ".") ? dir : "#{project}/#{dir}"
          excluded = EXCLUDED.map { |path| (project == ".") ? path : "#{project}/#{path}" }
          ProjectFiles.glob(@root, base, "**/*.{rb,rake,erb,haml,slim}", exclude: excluded, project_root: project)
        end
        %w[bin exe].each do |dir|
          base = (project == ".") ? dir : "#{project}/#{dir}"
          paths.concat(ProjectFiles.glob(@root, base, "**/*", project_root: project))
        end
        recurring = (project == ".") ? "config/recurring.yml" : "#{project}/config/recurring.yml"
        paths << recurring if ProjectFiles.file?(@root, recurring)
        paths
      end

      def index(path)
        row = {path: path, lines: 0, constants: [], methods: [], effects: []}
        process_source(path, row, read_source(path))
      rescue ArgumentError => error
        files[path] = row
        definitions[path] = nil if @definition_paths.key?(path)
        incomplete(row, error.message.delete_prefix("#{path}: "), :parse_failure)
      rescue EncodingError, SystemCallError => error
        files[path] = row
        definitions[path] = nil if @definition_paths.key?(path)
        incomplete(row, error.message.delete_prefix("#{path}: "), :read_failure)
      end

      def process_source(path, row, source)
        return unless source
        files[path] = row
        row[:lines] = source.each_line.count
        case File.extname(path)
        when ".yml" then schedule(path, source)
        when ".erb" then ruby(path, erb_code(source), row)
        when ".haml", ".slim" then incomplete(row, "template body not analyzed")
        else ruby(path, source, row)
        end
      end

      def read_source(path)
        file = File.join(@root, path)
        return File.binread(file) unless path.start_with?("bin/", "exe/")
        local = layout.local_path(path)
        return unless ["", ".rb"].include?(File.extname(local))
        File.open(file, "rb") do |io|
          header = io.gets(256).to_s
          header + io.read if local.end_with?(".rb") || header.match?(/\A#!.*\bruby\b/)
        end
      end

      def ruby(path, source, row)
        facts = RubyFacts.new(source, path, layout: @layout)
        record_namespaces(path, facts)
        definitions[path] = facts.entries if @definition_paths.key?(path)
        row.merge!(constants: facts.constants, methods: facts.metrics, effects: facts.effects.to_a.sort)
        references[path] = facts.references.uniq
        warning_details.concat(facts.warnings)
        facts.fingerprints.each { |line, key| @bodies[key] << "#{path}:#{line}" } unless Audit.test?(path, layout: layout)
      end

      def record_namespaces(path, facts)
        return if Audit.test?(path, layout: layout)
        facts.entries.each { |entry| @namespaces[entry.name][path] = true if entry.namespace }
      end

      def erb_code(source)
        code = +"".b
        offset = 0
        while (opening = source.index("<%", offset))
          code << "\n" * source[offset...opening].count("\n")
          closing = source.index("%>", opening + 2)
          raise ArgumentError, "unterminated ERB tag at line #{code.count("\n") + 1}" unless closing
          tag = source[(opening + 2)...closing]
          if tag.start_with?("#", "%")
            code << "\n" * tag.count("\n")
          else
            code << tag.sub(/\A(?:==?|-)/, "").delete_suffix("-") << ";"
          end
          offset = closing + 2
        end
        code
      end

      def schedule(path, source)
        references[path] = source.each_line.with_index(1).filter_map do |line, number|
          match = line.match(/\A\s*class:\s*["']?((?:::)?[A-Z][\w:]*)["']?\s*(?:#.*)?\z/)
          Reference.new(:scheduled, match[1], number, []) if match
        end
      end

      def incomplete(row, reason, kind = :unsupported_template)
        row[:incomplete] = true
        warn(path: row[:path], kind: kind, message: reason)
      end
    end
  end
end
