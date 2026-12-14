# frozen_string_literal: true

module ActiveImpact
  class Audit
    class Index
      SOURCE_DIRECTORIES = %w[app lib config db spec test].freeze
      EXCLUDED = %w[app/assets/ app/javascript/ spec/fixtures/ test/fixtures/].freeze
      private_constant :SOURCE_DIRECTORIES

      attr_reader :root, :files, :references, :warning_details, :duplicates, :definitions

      def initialize(root, definition_paths: [])
        @root = File.realpath(root)
        raise ArgumentError, "Expected a project directory" unless File.directory?(@root)
        @definition_paths = definition_paths.to_h { |path| [path, true] }
        @files = {}
        @references = {}
        @definitions = {}
        @warning_details = []
        @bodies = Hash.new { |hash, key| hash[key] = [] }
        source_paths.each { |path| index(path) }
        @duplicates = @bodies.values.select { |locations| locations.size > 1 }
        @bodies.clear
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
        historical = Hash.new { |hash, name| hash[name] = [] }
        sources.each do |path, source|
          facts = RubyFacts.new(source, path)
          previous_definitions[path] = facts.entries
          facts.constants.each { |name| historical[name] << path }
        rescue ArgumentError => error
          previous_definitions[path] = error
          warn(path: path, kind: :baseline_parse, message: "Baseline #{error.message}")
        end
        historical
      end

      private

      def source_paths
        paths = SOURCE_DIRECTORIES.flat_map { |dir| ProjectFiles.glob(@root, dir, "**/*.{rb,rake,erb,haml,slim}", exclude: EXCLUDED) }
        %w[bin exe].each { |dir| paths.concat(ProjectFiles.glob(@root, dir, "**/*")) }
        paths << "config/recurring.yml" if ProjectFiles.file?(@root, "config/recurring.yml")
        paths.sort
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
        return unless ["", ".rb"].include?(File.extname(path))
        File.open(file, "rb") do |io|
          header = io.gets(256).to_s
          header + io.read if path.end_with?(".rb") || header.match?(/\A#!.*\bruby\b/)
        end
      end

      def ruby(path, source, row)
        facts = RubyFacts.new(source, path)
        definitions[path] = facts.entries if @definition_paths.key?(path)
        row.merge!(constants: facts.constants, methods: facts.metrics, effects: facts.effects.to_a.sort)
        references[path] = facts.references.uniq
        warning_details.concat(facts.warnings)
        facts.fingerprints.each { |line, key| @bodies[key] << "#{path}:#{line}" } unless Audit.test?(path)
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
