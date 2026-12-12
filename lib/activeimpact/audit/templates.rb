# frozen_string_literal: true

module ActiveImpact
  class Audit
    class Templates
      def initialize(files)
        @files = files
        @views = Hash.new { |hash, key| hash[key] = [] }
        @sidecars = Hash.new { |hash, key| hash[key] = [] }
        files.each_key do |path|
          next unless path.end_with?(".erb", ".slim", ".haml")
          stem = path.sub(/\.[^\/]+\z/, "")
          if path.start_with?("app/views/")
            @views[stem.delete_prefix("app/views/")] << path
          elsif path.start_with?("app/components/")
            @sidecars[sidecar_owner(stem)] << path
          end
        end
      end

      def each_owner
        @sidecars.each do |owner, paths|
          paths.each { |path| yield owner, path, :sidecar, nil } if @files.key?(owner)
        end
        @files.each do |path, row|
          directory = view_directory(path)
          next unless directory && !path.start_with?("app/views/")
          row[:methods].each do |method|
            next unless method[:name].include?("#")
            key = "#{directory}/#{method[:name].split("#").last}"
            @views.fetch(key, []).each do |target|
              yield path, target, :implicit_view, method[:line] unless File.basename(target).start_with?("_")
            end
          end
        end
      end

      def render_targets(source, target, kind)
        key = target.delete_prefix("/")
        dir = view_directory(source)
        key = "#{dir}/#{key}" if dir && dir != "." && !target.include?("/")
        if kind == :partial
          prefix, _, basename = key.rpartition("/")
          key = "#{prefix}/_#{basename.delete_prefix("_")}".delete_prefix("/")
        end
        @views.fetch(key, [])
      end

      private

      def sidecar_owner(stem)
        owner = "#{stem}.rb"
        directory = File.dirname(stem)
        return owner if @files.key?(owner) || File.basename(directory) != File.basename(stem)
        "#{directory}.rb"
      end

      def view_directory(path)
        case path
        when %r{\Aapp/controllers/(.+)_controller\.rb\z}, %r{\Aapp/mailers/(.+)\.rb\z}
          $1
        when %r{\Aapp/views/(.+)\z}
          File.dirname($1)
        end
      end
    end
  end
end
