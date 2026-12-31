require 'digest'

class PhotoAssets
  WIDTHS = [360, 480, 640, 800, 960, 1280, 1600, 1872].freeze
  BROR = '/assets/images/bror-workbench.jpg'

  def initialize(directory)
    @directory = directory
    @variants = {}
    @convert = %w[magick convert].find do |tool|
      ENV.fetch('PATH').split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, tool)) }
    end
    return if @convert

    message = 'ImageMagick unavailable, using original images'
    raise message if ENV['CI'] == 'true'

    warn message
  end

  def attributes(src, width)
    return unless @convert && src.match?(/\.(?:jpe?g|png|webp)\z/i)

    srcset = @variants[src] ||= generate(src, width)
    return if srcset.empty?

    desktop = src == BROR ? 'calc(60vw - 1.2rem), 468px' : 'calc(80vw - 1.6rem), 624px'
    sizes = "(max-width: 600px) calc(100vw - 2rem), (max-width: 812px) #{desktop}"
    %( srcset="#{srcset}" sizes="#{sizes}")
  end

  private

  def generate(src, width)
    input = File.join(__dir__, '..', src)
    digest = Digest::SHA256.file(input).hexdigest[0, 12]
    widths = WIDTHS.select { |candidate| candidate < width }
    widths << width if width <= WIDTHS.last
    variants = []
    widths.each do |candidate|
      break if candidate == width && src.end_with?('.webp')

      name = "#{File.basename(src, '.*')}-#{digest}-#{candidate}.webp"
      output = File.join(@directory, name)
      options = src.end_with?('.png') ? %w[-define webp:lossless=true] : %w[-quality 82]
      success = system(@convert, input, '-auto-orient', '-resize', "#{candidate}x>",
                       *options, output)
      unless success
        raise "WebP conversion failed for #{src}" if ENV['CI'] == 'true'

        warn "WebP conversion failed for #{src}, using original"
        return ''
      end
      if File.size(output) >= File.size(input)
        File.delete(output)
        break
      end
      variants << "/assets/images/#{name} #{candidate}w"
      return variants.join(', ') if candidate == width
    end
    variants << "#{src} #{width}w"
    variants.join(', ')
  end
end
