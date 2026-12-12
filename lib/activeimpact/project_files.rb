# frozen_string_literal: true

module ActiveImpact
  module ProjectFiles
    # The caller supplies a canonical root. Equality excludes links to both
    # external files and other locations inside the project.
    def self.file?(root, path)
      file = File.join(root, path)
      regular?(file) && File.realpath(file) == file
    rescue Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP, Errno::EACCES
      false
    end

    def self.glob(root, directory, pattern)
      return [] unless directory == "." || File.lstat(File.join(root, directory)).directory?
      prefix = (directory == ".") ? "" : "#{directory}/"
      # Recursive glob skips symlinked descendants once the starting directory is checked.
      Dir.glob("#{prefix}#{pattern}", base: root).select { |path| regular?(File.join(root, path)) }
    rescue Errno::ENOENT, Errno::ENOTDIR, Errno::EACCES
      []
    end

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
