# frozen_string_literal: true

module ActiveImpact
  class Audit
    class Templates
      def initialize(files, layout: nil)
        @files = files
        @layout = layout
        @views = Hash.new { |hash, key| hash[key] = [] }
        @sidecars = Hash.new { |hash, key| hash[key] = [] }
        files.each_key do |path|
          next unless path.end_with?(".erb", ".slim", ".haml")
          root = owner(path)
          stem = local_path(path).sub(/\.[^\/]+\z/, "")
          if stem.start_with?("app/views/")
            @views[qualified(root, stem.delete_prefix("app/views/"))] << path
          elsif stem.start_with?("app/components/")
            @sidecars[sidecar_owner(stem, root)] << path
          end
        end
      end

      def each_owner
        @sidecars.each do |owner, paths|
          paths.each { |path| yield owner, path, :sidecar, nil } if @files.key?(owner)
        end
        @files.each do |path, row|
          local = local_path(path)
          directory = view_directory(local)
          next unless directory && !local.start_with?("app/views/")
          row[:methods].each do |method|
            next unless method[:name].include?("#")
            key = qualified(owner(path), "#{directory}/#{method[:name].split("#").last}")
            @views.fetch(key, []).each do |target|
              yield path, target, :implicit_view, method[:line] unless File.basename(target).start_with?("_")
            end
          end
        end
      end

      def render_targets(source, target, kind)
        key = target.delete_prefix("/")
        local = local_path(source)
        dir = view_directory(local)
        key = "#{dir}/#{key}" if dir && dir != "." && !target.include?("/")
        key = qualified(owner(source), key) if owner(source) != "." && !target.start_with?("/")
        if kind == :partial
          prefix, _, basename = key.rpartition("/")
          key = "#{prefix}/_#{basename.delete_prefix("_")}".delete_prefix("/")
        end
        @views.fetch(key, [])
      end

      private

      def sidecar_owner(stem, root)
        owner = qualified(root, "#{stem}.rb")
        directory = File.dirname(stem)
        return owner if @files.key?(owner) || File.basename(directory) != File.basename(stem)
        qualified(root, "#{directory}.rb")
      end

      def owner(path)
        @layout ? @layout.owner(path) : "."
      end

      def local_path(path)
        @layout ? @layout.local_path(path) : path
      end

      def qualified(root, path)
        (root == ".") ? path : "#{root}/#{path}"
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
