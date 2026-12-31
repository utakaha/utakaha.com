require 'cgi'
require 'ipaddr'
require 'json'
require 'net/http'
require 'socket'
require 'timeout'
require 'uri'

class LinkCards
  BLOCKED = %w[
    0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16
    172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.88.99.0/24 192.168.0.0/16
    198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/3
    2001::/23 2001:db8::/32 2002::/16 3fff::/20
  ].map { |range| IPAddr.new(range) }
  GLOBAL_IPV6 = IPAddr.new('2000::/3')
  MAX_BYTES = 1_000_000

  def initialize
    @cards = {}
  end

  def fetch(url)
    @cards[url] ||= fetch_card(url)
  end

  private

  def fetch_card(url)
    uri = nil
    Timeout.timeout(4) do
      uri = URI.parse(url)
      card = download(uri) || {}
      if uri.host == 'chatgpt.com' && uri.path == '/' && !card['image']
        overview = download(uri.merge('/overview/'))
        card = overview.merge(card.slice('title')) if overview&.dig('image')
      end
      card
    end
  rescue StandardError => error
    if ENV['CI'] == 'true' && !uri
      log_download(nil, { reason: 'exception', bytes: 0, exception: error.class.name })
    end
    {}
  end

  def public_ip?(address)
    ip = IPAddr.new(address).native
    (ip.ipv4? || GLOBAL_IPV6.include?(ip)) && BLOCKED.none? { |range| range.include?(ip) }
  end

  def public_address(host)
    addresses = Addrinfo.getaddrinfo(host, nil, nil, :STREAM).map(&:ip_address)
    addresses.find { |address| public_ip?(address) }
  end

  def download(uri, redirects = 3)
    diagnostic = { reason: 'invalid_url', bytes: 0 }
    return unless uri.is_a?(URI::HTTP) && uri.hostname && !uri.userinfo
    return unless uri.port == uri.default_port

    diagnostic[:reason] = 'no_public_address'
    address = public_address(uri.hostname)
    return unless address

    diagnostic[:reason] = 'request'
    http = Net::HTTP.new(uri.hostname, uri.port, nil)
    http.use_ssl = uri.scheme == 'https'
    # 接続時の再名前解決で内部IPに切り替わるのを防ぐ。
    http.ipaddr = address
    http.open_timeout = http.read_timeout = http.write_timeout = 2
    http.max_retries = 0
    request = Net::HTTP::Get.new(uri, 'Accept-Encoding' => 'identity', 'User-Agent' => 'utakaha.com')
    http.start do
      http.request(request) do |response|
        diagnostic[:status] = response.code
        if response.is_a?(Net::HTTPRedirection) && redirects.positive? && response['location']
          target = uri.merge(response['location'])
          diagnostic[:reason] = 'redirect'
          diagnostic[:redirect] = target
          return download(target, redirects - 1)
        end

        diagnostic[:card] = read_card(response, uri, diagnostic)
        return diagnostic[:card]
      end
    end
  rescue StandardError => error
    diagnostic[:reason] = 'exception'
    diagnostic[:exception] = error.class.name
    raise
  ensure
    log_download(uri, diagnostic) if ENV['CI'] == 'true'
  end

  def log_download(uri, diagnostic)
    card = diagnostic.delete(:card) || {}
    diagnostic[:url] = log_url(uri)
    diagnostic[:redirect] = log_url(diagnostic[:redirect]) if diagnostic[:redirect]
    diagnostic[:image] = card['image'] ? log_url(URI.parse(card['image'])) : 'none'
    title = card['title'].to_s
    title = log_url(uri) if title == uri.to_s
    title = title.split(/[?#]/, 2).first.to_s
    title = title.gsub(%r{https?://[^\s/]+@}i, '[redacted]@')
    title = title.gsub(/\b(?:token|password|secret|api[_-]?key|authorization|cookie|signature)\b\s*[:=].*/i, '[redacted]')
    diagnostic[:title] = title[0, 160].gsub('::', ': :').gsub('##[', '# #[')
    line = JSON.generate(diagnostic)
    line = line.gsub(/[\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]/, ' ')
    warn "link_card #{line}"
  rescue StandardError
    nil
  end

  def log_url(uri)
    return '[invalid]' unless uri.is_a?(URI::HTTP) && uri.hostname

    port = uri.port == uri.default_port ? '' : ":#{uri.port}"
    path = uri.path.sub(%r{/(?:token|password|secret|api[_-]?key|auth|session|signature)(?:/|=).*}i, '/[redacted]')
    url = "#{uri.scheme}://#{uri.host}#{port}#{path[0, 256]}"
    url.gsub('::', ': :')
  end

  def read_card(response, uri, diagnostic)
    diagnostic[:reason] = 'http_status'
    return unless response.is_a?(Net::HTTPSuccess)
    diagnostic[:reason] = 'content_type'
    return unless %w[text/html application/xhtml+xml].include?(response.content_type)
    diagnostic[:reason] = 'content_encoding'
    return unless [nil, 'identity'].include?(response['content-encoding'])

    charset = response.type_params['charset'] || 'UTF-8'
    body = String.new(encoding: Encoding::BINARY)
    diagnostic[:reason] = 'end_of_body'
    response.read_body do |chunk|
      diagnostic[:bytes] += chunk.bytesize
      body << chunk.byteslice(0, MAX_BYTES - body.bytesize)
      if (boundary = body.index(%r{</head\s*>|<body\b}i))
        diagnostic[:reason] = 'head'
        return metadata(decode(body.byteslice(0, boundary), charset), uri)
      end
      if body.bytesize == MAX_BYTES
        diagnostic[:reason] = 'byte_limit'
        break
      end
    end

    metadata(decode(body, charset), uri)
  end

  def decode(body, charset)
    body.force_encoding(charset).encode('UTF-8', invalid: :replace, undef: :replace)
  end

  def parse_attributes(attributes)
    values = {}
    attributes.scan(/([^\s=]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/) do |name, double, single, bare|
      values[name.downcase] ||= CGI.unescapeHTML(double || single || bare).strip
    end
    values
  end

  def metadata(html, uri)
    properties = {}
    html.scan(/<!--.*?-->|<(script|style|title)\b[^>]*>(.*?)<\/\1\s*>|<meta\b((?:[^"'<>]|"[^"]*"|'[^']*')*)>/im) do |tag, content, attributes|
      if tag&.casecmp?('title')
        properties['title'] ||= CGI.unescapeHTML(content).strip
      elsif attributes
        meta = parse_attributes(attributes)
        key = (meta['property'] || meta['name'])&.downcase
        properties[key] ||= meta['content'] unless meta['content'].to_s.empty?
      end
    end

    title = properties['og:title'] || properties['title']
    image = properties['og:image'] || properties['og:image:url'] || properties['twitter:image']
    return if title.to_s.empty? && !image

    card = { 'title' => title.to_s.empty? ? uri.to_s : title[0, 500] }
    card['image'] = image_url(uri, image) if image
    card['alt'] = properties['og:image:alt'] if properties['og:image:alt']
    width = properties['og:image:width'].to_i
    height = properties['og:image:height'].to_i
    card['wide'] = height.positive? && width > height
    card
  end

  def image_url(uri, image)
    target = uri.merge(image)
    return unless target.is_a?(URI::HTTP) && target.hostname && !target.userinfo
    return unless target.port == target.default_port
    return if target.hostname.match?(/(?:\A|\.)localhost\.?\z/i)
    return if target.hostname.match?(/\A[\d.]+\z|:/) && !public_ip?(target.hostname)

    target.to_s
  rescue URI::Error, IPAddr::Error
    nil
  end
end
