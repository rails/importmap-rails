require "pathname"

module Importmap
  module Paths
    DEFAULT_PATH = "config/importmap.rb"

    module_function

    def normalize(*paths)
      paths = paths.flatten
      paths = [DEFAULT_PATH] if paths.empty?
      paths.map { |path| Pathname.new(path) }.uniq
    end
  end
end
