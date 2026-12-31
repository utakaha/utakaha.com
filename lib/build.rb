require 'erb'
require 'fileutils'
require 'redcarpet'
require 'rouge'
require 'rouge/plugins/redcarpet'
require 'yaml'

require_relative 'template_renderer'
require_relative 'post'
require_relative 'link_cards'
require_relative 'image_dimensions'
require_relative 'font_assets'
require_relative 'photo_assets'

class Render < Redcarpet::Render::HTML
  include Rouge::Plugins::Redcarpet

  def initialize(cards = LinkCards.new, photos = nil)
    super()
    @cards = cards
    @photos = photos
    @paragraphs = 0
    @first_photo = true
  end

  def paragraph(text)
    @paragraphs += 1
    url = CGI.unescapeHTML(text.strip)
    uri = http_uri(url)
    return "\n<p>#{text}</p>\n" unless uri

    link_card(url, uri.host.delete_prefix('www.'))
  end

  def image(src, title, alt)
    attributes = %(src="#{CGI.escapeHTML(src)}" alt="#{CGI.escapeHTML(alt.to_s)}")
    attributes << %( title="#{CGI.escapeHTML(title)}") if title
    size = ImageDimensions.read(src)
    if size&.all?(&:positive?)
      width, height = size
      attributes << %( width="#{width}" height="#{height}")
      portrait = height > width
      attributes << ' class="portrait"' if portrait
      attributes << @photos.attributes(src, width, portrait: portrait).to_s if @photos
      if @first_photo && @paragraphs <= 1
        attributes << ' fetchpriority="high"'
      end
      @first_photo = false
    end
    "<img #{attributes}>"
  end

  private

  def link_card(url, host)
    card = @cards.fetch(url)
    return %(<p><a href="#{CGI.escapeHTML(url)}">#{CGI.escapeHTML(url)}</a></p>\n) if card.empty?

    title = card.fetch('title', url)
    <<~HTML

      <p><a href="#{CGI.escapeHTML(url)}" class="link-card">
        #{card_image(card, title)}<span>
          <span>#{CGI.escapeHTML(title)}</span>
          <small>#{CGI.escapeHTML(host)}</small>
        </span>
      </a></p>
    HTML
  end

  def http_uri(url)
    return unless url.is_a?(String) && url.match?(%r{\Ahttps?://}i)

    uri = URI.parse(url)
    uri if uri.host && !uri.host.empty? && !uri.userinfo && uri.port.between?(1, 65_535)
  rescue URI::InvalidURIError
    nil
  end

  def card_image(card, title)
    image = card['image']
    return '' unless http_uri(image)

    css = card['wide'] ? ' class="link-card-wide-image"' : ''
    alt = CGI.escapeHTML(card.fetch('alt', title))
    %(<img src="#{CGI.escapeHTML(image)}" alt="#{alt}" loading="lazy"#{css}>\n  )
  end
end

class Build
  ROOT_PATH = File.expand_path('..', __dir__)
  BASE_URL = 'https://utakaha.com'
  FEED_URL = "#{BASE_URL}/feed.xml"
  FEED_TITLE = '@utakaha'
  FEED_AUTHOR = 'utakaha'

  def start(cards = LinkCards.new, preview: false)
    Dir.mktmpdir do |directory|
      @posts = Post.all(cards, PhotoAssets.new(directory))
      remove_public_dir
      build_assets
      FileUtils.cp_r("#{directory}/.", File.join(public_dir, 'assets/images'))
    end
    build_index_page
    build_post_pages
    build_atom_feed
    build_cloudflare_pages_redirects
    build_404_page
    FontAssets.new(public_dir).build(preview: preview)
  end

  private

  def public_dir
    File.expand_path('public/', ROOT_PATH)
  end

  def remove_public_dir
    public_files = Dir.glob(public_dir + '/*')
    FileUtils.rm_rf(public_files)
  end

  def build_assets
    assets_src_dir = File.expand_path('assets/', ROOT_PATH)
    assets_dst_dir = File.expand_path('public/assets/', ROOT_PATH)
    FileUtils.mkdir_p(assets_dst_dir)
    assets = Dir.glob(assets_src_dir + '/*').reject { |path| path.end_with?('.ttf') }
    FileUtils.cp_r(assets, assets_dst_dir)
  end
  
  def posts
    @posts
  end

  def build_index_page
    index_template_path = File.expand_path('templates/index.html.erb', ROOT_PATH)
    index_template = File.read(index_template_path)
    title = "@utakaha"
    description = "The personal website of utakaha."
    renderer = TemplateRenderer.new(
      index_template,
      posts: posts,
      title: title,
      description: description
    )
    result = renderer.render
    File.open(File.expand_path('public/index.html', ROOT_PATH), 'w') do |file|
      file.write(result)
    end
  end

  def build_post_pages
    post_template_path = File.expand_path('templates/post.html.erb', ROOT_PATH)
    post_template = File.read(post_template_path)

    FileUtils.mkdir_p(File.join(public_dir, 'posts'))

    posts.each do |post|
      renderer = TemplateRenderer.new(
                   post_template, 
                   title: post.title, 
                   date: post.date, 
                   content: post.content,
                   highlight: post.content.include?('<div class="highlight">'),
                   description: post.summary
                 )
      result = renderer.render
      output_path = File.expand_path("public/posts/#{post.slug}.html", ROOT_PATH)

      File.open(output_path, 'w') do |file|
        file.write(result)
      end
    end
  end

  def build_atom_feed
    feed_template_path = File.expand_path('templates/feed.xml.erb', ROOT_PATH)
    feed_template = File.read(feed_template_path)
    renderer = TemplateRenderer.new(
      feed_template,
      posts: posts,
      feed_url: FEED_URL,
      feed_title: FEED_TITLE,
      feed_author: FEED_AUTHOR,
      base_url: BASE_URL,
      feed_updated_at: feed_updated_at
    )
    feed = renderer.render
    File.open(File.expand_path('public/feed.xml', ROOT_PATH), 'w') do |file|
      file.write(feed)
    end
  end

  def build_cloudflare_pages_redirects
    redirects = <<~REDIRECTS
      /feed /feed.xml 301
      /atom /feed.xml 301
      /rss /feed.xml 301
    REDIRECTS
    File.open(File.expand_path('public/_redirects', ROOT_PATH), 'w') do |file|
      file.write(redirects)
    end
  end

  def build_404_page
    not_found_template_template_path = File.expand_path('templates/404.html.erb', ROOT_PATH)
    not_found_template = File.read(not_found_template_template_path)
    title = "404 Not Found"
    description = "The page you are looking for is not here."
    renderer = TemplateRenderer.new(
      not_found_template,
      title: title,
      description: description
    )
    result = renderer.render
    File.open(File.expand_path('public/404.html', ROOT_PATH), 'w') do |file|
      file.write(result)
    end
  end

  def feed_updated_at
    posts.first&.published_at || Time.new(1970, 1, 1, 0, 0, 0, "+09:00")
  end
end
