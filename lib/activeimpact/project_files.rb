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
          pending << path if stat.directory? && !exclude.include?("#{path}/")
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
