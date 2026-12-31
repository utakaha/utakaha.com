module ImageDimensions
  def self.read(src)
    return unless src.match?(%r{\A/assets/images/[\w.-]+\z})

    path = File.join(__dir__, '..', src)
    return unless File.file?(path) && !File.symlink?(path)

    File.open(path, 'rb') do |file|
      header = file.read(30)
      next unless header&.size == 30

      case header
      when /\A\x89PNG\r\n\x1a\n.{4}IHDR/mn
        header.unpack('@16N2')
      when /\AGIF8[79]a/
        header.unpack('@6v2')
      when /\ARIFF.{4}WEBPVP8 /m
        header.unpack('@26v2').map { |value| value & 0x3fff }
      when /\ARIFF.{4}WEBPVP8X/m
        [24, 27].map do |offset|
          low, high = header.unpack("@#{offset}vC")
          (high << 16) + low + 1
        end
      when /\ARIFF.{4}WEBPVP8L/m
        size = header.unpack1('@21V')
        [(size & 0x3fff) + 1, ((size >> 14) & 0x3fff) + 1]
      when /\A\xff\xd8/n
        file.rewind
        jpeg(file)
      end
    end
  end

  def self.jpeg(file)
    file.seek(2)
    while file.getbyte == 0xff
      marker = file.getbyte
      next if marker == 0xff
      return if !marker || marker == 0xda || marker == 0xd9

      length = file.read(2)&.unpack1('n')
      return unless length && length >= 2
      if [0xc0, 0xc1, 0xc2].include?(marker)
        return file.read(5)&.unpack('xnn')&.reverse
      end

      file.seek(length - 2, IO::SEEK_CUR)
    end
  end
  private_class_method :jpeg
end
