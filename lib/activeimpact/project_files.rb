# frozen_string_literal: true

module ActiveImpact
  module ProjectFiles
    INPUT_DIRECTORIES = %w[app lib config db spec test bin exe].freeze
    IGNORED_DIRECTORIES = %w[vendor tmp log coverage cache node_modules dist build .bundle fixtures].freeze
    OPTIONAL_INPUTS = %w[.activeimpact.yml .rspec-local].freeze
    ROOT_INPUTS = %w[.rspec .rspec-local .activeimpact.yml .ruby-version .tool-versions .gitignore .standard.yml .rubocop.yml
      .simplecov Gemfile Gemfile.lock Rakefile package.json .bundle/config].freeze
    LOCKFILES = %w[package-lock.json yarn.lock pnpm-lock.yaml bun.lockb Cargo.lock].freeze

    def self.verification_input?(path, layout: nil)
      return layout.verification_input?(path) if layout
      return true if path.start_with?(*INPUT_DIRECTORIES.map { |directory| "#{directory}/" })
      return true if ROOT_INPUTS.include?(path) || %w[.gitignore package.json].include?(File.basename(path))
      LOCKFILES.include?(File.basename(path)) || File.basename(path).end_with?(".lock", ".gemspec")
    end

    # The caller supplies a canonical root. Equality excludes links to both
    # external files and other locations inside the project.
    def self.file?(root, path)
      file = File.join(root, path)
      regular?(file) && File.realpath(file) == file
    rescue Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP, Errno::EACCES
      false
    end

    # Dir.glob silently skips unreadable directories. Let traversal errors reach
    # the caller so partial trees cannot look like complete results.
    def self.glob(root, directory, pattern, exclude: [])
      return [] unless directory == "." || directory?(File.join(root, directory))
      pending = [(directory == ".") ? "" : directory]
      files = []
      until pending.empty?
        parent = pending.pop
        Dir.each_child(File.join(root, parent)) do |name|
          next if name.start_with?(".")
          path = parent.empty? ? name : File.join(parent, name)
          stat = File.lstat(File.join(root, path))
          pending << path if stat.directory? && !exclude.include?("#{path}/") &&
            !IGNORED_DIRECTORIES.include?(name)
          files << path if stat.file? && File.fnmatch?(pattern, path, File::FNM_PATHNAME | File::FNM_EXTGLOB)
        end
      end
      files.sort
    end

    def self.directory?(file)
      File.lstat(file).directory?
    rescue Errno::ENOENT, Errno::ENOTDIR
      false
    end
    private_class_method :directory?

    def self.regular?(file)
      File.lstat(file).file?
    rescue Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP, Errno::EACCES
      false
    end
    private_class_method :regular?

    def self.symlink?(root, path)
      path.split("/").any? do |part|
        root = File.join(root, part)
        File.symlink?(root)
      end
    end
  end
end
