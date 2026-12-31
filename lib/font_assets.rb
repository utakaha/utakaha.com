require 'digest'
require 'tmpdir'
require 'cgi'

class FontAssets
  FACES = %w[NotoSansJP-Regular NotoSansJP-Bold].freeze

  def initialize(public_dir)
    @public_dir = public_dir
    @assets = File.join(public_dir, 'assets')
  end

  def build(preview: false)
    pages = Dir[File.join(@public_dir, '**/*.html')]
    names = preview ? FACES.to_h { |face| [face, "#{face}.ttf"] } : subsets(pages)

    css_path = File.join(@assets, 'styles.css')
    css = File.read(css_path)
    names.each do |face, name|
      css.sub!("#{face}.woff2", name)
      css.sub!('format("woff2")', 'format("truetype")') if name.end_with?('.ttf')
    end
    File.write(css_path, css)
    version = Digest::SHA256.hexdigest(css)[0, 12]
    pages.each do |page|
      html = File.read(page)
      html.sub!('/assets/styles.css', "/assets/styles.css?v=#{version}")
      names.each do |face, name|
        html.sub!("#{face}.woff2", name)
        html.sub!('font/woff2', 'font/ttf') if name.end_with?('.ttf')
      end
      File.write(page, html)
    end
  end

  private

  def subsets(pages)
    text = pages.map { |path| page_text(File.read(path)) }.join
    Dir.mktmpdir do |dir|
      characters = File.join(dir, 'characters.txt')
      File.write(characters, text.chars.uniq.sort.join)
      FACES.to_h { |face| [face, generate(face, characters, dir)] }
    end
  end

  def page_text(html)
    html = html.gsub(/<!--.*?-->|<(script|style)\b[^>]*>.*?<\/\1>/im, '')
    alt = html.scan(/<img\b[^>]*?\balt="([^"]*)"/i).join
    text = html.gsub(/<[^>]*>/, '') + alt
    CGI.unescapeHTML(text.gsub('&mdash;', '—').gsub('&nbsp;', "\u00a0"))
  end

  def generate(face, characters, dir)
    source = File.join(__dir__, '..', 'assets', "#{face}.ttf")
    subset = File.join(dir, "#{face}.ttf")
    success = system('hb-subset', source, "--text-file=#{characters}", '--name-IDs=*',
                     '--name-languages=*', '--name-legacy', "-o", subset) &&
              system('woff2_compress', subset)
    if success
      output = File.join(dir, "#{face}.woff2")
    else
      raise "Font subsetting failed for #{face}" if ENV['CI'] == 'true'

      warn "Font subsetting failed for #{face}, using original TTF"
      output = source
    end
    digest = Digest::SHA256.file(output).hexdigest[0, 12]
    name = "#{face}-#{digest}#{File.extname(output)}"
    FileUtils.cp(output, File.join(@assets, name))
    name
  end
end
