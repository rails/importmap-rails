require "net/http"
require "uri"
require "json"

class Importmap::Packager
  PIN_REGEX = /#{Importmap::Map::PIN_REGEX}(.*)/.freeze # :nodoc:
  PRELOAD_OPTION_REGEXP = /preload:\s*(\[[^\]]+\]|true|false|["'][^"']*["'])/.freeze # :nodoc:

  Error        = Class.new(StandardError)
  HTTPError    = Class.new(Error)
  ServiceError = Error.new(Error)

  singleton_class.attr_accessor :endpoint
  self.endpoint = URI("https://api.jspm.io/generate")

  attr_reader :vendor_path, :importmap_paths

  def initialize(*importmap_paths, vendor_path: "vendor/javascript")
    @importmap_paths = importmap_paths.flatten
    @importmap_paths = ["config/importmap.rb"] if @importmap_paths.empty?
    @importmap_paths = @importmap_paths.map { |path| Pathname.new(path) }.uniq
    @vendor_path     = Pathname.new(vendor_path)
  end

  def import(*packages, env: "production", from: "jspm")
    response = post_json({
      "install"      => Array(packages),
      "flattenScope" => true,
      "env"          => [ "browser", "module", env ],
      "provider"     => normalize_provider(from),
    })

    case response.code
    when "200"
      extract_parsed_response(response)
    when "404", "401"
      nil
    else
      handle_failure_response(response)
    end
  end

  def pin_for(package, url = nil, preloads: nil)
    to = url ? %(, to: "#{url}") : ""
    preload_param = preload(preloads)

     %(pin "#{package}") + to + preload_param
  end

  def vendored_pin_for(package, url, preloads = nil)
    filename = package_filename(package)
    version  = extract_package_version_from(url)
    to = "#{package}.js" != filename ? filename : nil

    pin_for(package, to, preloads: preloads) + %( # #{version})
  end

  def packaged?(package)
    importmap.match(Importmap::Map.pin_line_regexp_for(package))
  end

  def update_pin(package, pin)
    pattern = Importmap::Map.pin_line_regexp_for(package)
    existing_pins = importmap_paths.filter_map do |path|
      next unless path.exist?

      content = File.read(path)
      [path, content] if content.match?(pattern)
    end

    if existing_pins.any?
      existing_pins.each { |path, content| File.write(path, content.gsub(pattern, pin)) }
    else
      path = importmap_paths.first
      content = path.exist? ? File.read(path) : ""
      content += "\n" unless content.empty? || content.end_with?("\n")
      content += "#{pin}\n"
      File.write(path, content)
    end

    @importmap = nil
  end

  def download(package, url)
    ensure_vendor_directory_exists
    remove_existing_package_file(package)
    download_package_file(package, url)
  end

  def remove(package)
    remove_existing_package_file(package)
    remove_package_from_importmap(package)
  end

  def extract_existing_pin_options(packages)
    return {} unless importmap_paths.any?(&:exist?)

    packages = Array(packages)

    all_package_options = build_package_options_lookup(importmap.lines)

    packages.to_h do |package|
      [package, all_package_options[package] || {}]
    end
  end

  private
    def build_package_options_lookup(lines)
      lines.each_with_object({}) do |line, package_options|
        match = line.strip.match(PIN_REGEX)

        if match
          package_name = match[1]
          options_part = match[2]

          preload_match = options_part.match(PRELOAD_OPTION_REGEXP)

          if preload_match
            preload = preload_from_string(preload_match[1])
            package_options[package_name] = { preload: preload }
          end
        end
      end
    end

    def preload_from_string(value)
      case value
      when "true"
        true
      when "false"
        false
      when /^\[.*\]$/
        JSON.parse(value)
      else
        value.gsub(/["']/, "")
      end
    end

    def preload(preloads)
      case Array(preloads)
      in []
        ""
      in ["true"] | [true]
        %(, preload: true)
      in ["false"] | [false]
        %(, preload: false)
      in [string]
        %(, preload: "#{string}")
      else
        %(, preload: #{preloads})
      end
    end

    def post_json(body)
      Net::HTTP.post(self.class.endpoint, body.to_json, "Content-Type" => "application/json")
    rescue => error
      raise HTTPError, "Unexpected transport error (#{error.class}: #{error.message})"
    end

    def normalize_provider(name)
      name.to_s == "jspm" ? "jspm.io" : name.to_s
    end

    def extract_parsed_response(response)
      parsed = JSON.parse(response.body)
      imports = parsed.dig("map", "imports")

      {
        imports: imports,
      }
    end

    def handle_failure_response(response)
      if error_message = parse_service_error(response)
        raise ServiceError, error_message
      else
        raise HTTPError, "Unexpected response code (#{response.code})"
      end
    end

    def parse_service_error(response)
      JSON.parse(response.body.to_s)["error"]
    rescue JSON::ParserError
      nil
    end

    def importmap
      @importmap ||= importmap_paths.select(&:exist?).map { |path| File.read(path) }.join("\n")
    end


    def ensure_vendor_directory_exists
      FileUtils.mkdir_p @vendor_path
    end

    def remove_existing_package_file(package)
      FileUtils.rm_rf vendored_package_path(package)
    end

    def remove_package_from_importmap(package)
      importmap_paths.each do |path|
        next unless path.exist?

        all_lines = File.readlines(path)
        with_lines_removed = all_lines.grep_v(Importmap::Map.pin_line_regexp_for(package))

        File.write(path, with_lines_removed.join)
      end
      @importmap = nil
      true
    end

    def download_package_file(package, url)
      response = Net::HTTP.get_response(URI(url))

      if response.code == "200"
        save_vendored_package(package, url, response.body)
      else
        handle_failure_response(response)
      end
    end

    def save_vendored_package(package, url, source)
      File.open(vendored_package_path(package), "w+") do |vendored_package|
        vendored_package.write "// #{package}#{extract_package_version_from(url)} downloaded from #{url}\n\n"

        vendored_package.write remove_sourcemap_comment_from(source).force_encoding("UTF-8")
      end
    end

    def remove_sourcemap_comment_from(source)
      source.gsub(/^\/\/# sourceMappingURL=.*/, "")
    end

    def vendored_package_path(package)
      @vendor_path.join(package_filename(package))
    end

    def package_filename(package)
      package.gsub("/", "--") + ".js"
    end

    def extract_package_version_from(url)
      url.match(/@\d+\.\d+\.\d+/)&.to_a&.first
    end
end
