# frozen_string_literal: true

# Cases adapted from the srcset tests of the lychee link checker (MIT OR Apache-2.0) and the WHATWG HTML
# "parse a srcset attribute" algorithm.
require 'support/linear_work'

RSpec.describe Html2rss::Html::Srcset do
  it 'keeps every regexp constant linear-time' do
    expect { LinearWork.assert_linear_regexps(described_class) }.not_to raise_error
  end

  def parsed(string) = described_class.parse(string).map { [_1.url, _1.descriptor] }

  describe '.parse' do
    it 'reads pixel density and width candidates', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      expect(parsed('image-1x.png 1x, image-2x.png 2x, image-3x.png 3x')).to eq(
        [['image-1x.png', '1x'], ['image-2x.png', '2x'], ['image-3x.png', '3x']]
      )
      expect(parsed('elva-320w.jpg 320w, elva-480w.jpg 480w, elva-800w.jpg 800w')).to eq(
        [['elva-320w.jpg', '320w'], ['elva-480w.jpg', '480w'], ['elva-800w.jpg', '800w']]
      )
    end

    it 'keeps commas inside URLs', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      expect(parsed('/a,b.jpg 1x, /c.jpg 480w')).to eq([['/a,b.jpg', '1x'], ['/c.jpg', '480w']])
      expect(parsed('image,with,commas.jpg 256w, another,image,with,commas.jpg 1w')).to eq(
        [['image,with,commas.jpg', '256w'], ['another,image,with,commas.jpg', '1w']]
      )
      expect(parsed('https://example.com/i/w_100,h_100/a.jpg 2x')).to eq([['https://example.com/i/w_100,h_100/a.jpg',
                                                                           '2x']])
    end

    it 'treats a candidate without descriptor as 1x and strips its trailing commas', :aggregate_failures do
      expect(parsed('/a.jpg,, /b.jpg 1x')).to eq([['/a.jpg', ''], ['/b.jpg', '1x']])
      expect(parsed('/a.jpg')).to eq([['/a.jpg', '']])
      expect(described_class.parse('/a.jpg').first.density).to eq(1.0)
    end

    it 'splits on any ASCII whitespace and skips empty candidates', :aggregate_failures do
      expect(parsed("  /a.jpg\t2x,/b.jpg\n3x ")).to eq([['/a.jpg', '2x'], ['/b.jpg', '3x']])
      expect(parsed(',, ,')).to eq([])
      expect(parsed('')).to eq([])
      expect(parsed(nil)).to eq([])
    end

    it 'drops only a candidate with invalid descriptors', :aggregate_failures do
      expect(parsed('/a.jpg 1x 2x, /b.jpg 2x')).to eq([['/b.jpg', '2x']])
      expect(parsed('/a.jpg 100w 100w, /b.jpg 1x 1w, /c.jpg 1h 2w 3h, /d.jpg 1x')).to eq([['/d.jpg', '1x']])
      expect(parsed('/a.jpg 100h, /b.jpg 2x')).to eq([['/b.jpg', '2x']])
      expect(parsed('/a.jpg 2q, /b.jpg -1x, /c.jpg 0w, /d.jpg 1.x, /e.jpg 1.2.3x, /f.jpg 1x')).to eq([['/f.jpg', '1x']])
    end

    it 'rejects malformed numbers, parentheses and unit case', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      expect(parsed('/a.jpg 1.5w, /b.jpg 1eax, /c.jpg 1e+x, /d.jpg 1x)), /e.jpg 2x')).to eq([['/e.jpg', '2x']])
      expect(described_class.parse('/a.jpg 1E1x').map(&:density)).to eq([10.0])
      expect(parsed(',/a.jpg 1x')).to eq([['/a.jpg', '1x']])
      expect(parsed('/a.jpg 1ex')).to eq([])
      expect(described_class.parse('/a.jpg 1e-1x, /b.jpg 1e+1x, /c.jpg 010w').map { [_1.density, _1.width] })
        .to eq([[0.1, nil], [10.0, nil], [1.0, 10]])
    end

    it 'follows WHATWG for h: an error alone or beside x, ignored beside w', :aggregate_failures do
      expect(parsed('/a.jpg 50h, /b.jpg 2x 50h, /c.jpg 50h 2x, /d.jpg 100w 50h')).to eq([['/d.jpg', '100w 50h']])
      expect(described_class.parse('/d.jpg 100w 50h').first.width).to eq(100)
    end

    it 'rejects a width beside a density in either order', :aggregate_failures do
      expect(parsed('/a.jpg 100w 2x, /b.jpg 2x 100w, /c.jpg 1x')).to eq([['/c.jpg', '1x']])
    end

    it 'yields nothing for an attribute over the length cap, and parses one at it', :aggregate_failures do
      at_cap = "/a.jpg 1x#{' ' * (described_class::MAX_CHARS - 9)}"
      expect(parsed(at_cap)).to eq([['/a.jpg', '1x']])
      expect(parsed("#{at_cap} ")).to eq([])
    end

    it 'reads exactly the valid non-negative floating-point densities', :aggregate_failures do
      valid = %w[1 0 1.5 .5 1e3 1.5e-2 1E+2 10 007]
      invalid = %w[. 1. 1.2.3 e1 1e 1e1e1 1ee -1 +1 1_0 0x1 NaN]
      expect(valid.map { described_class.parse("/a.jpg #{_1}x").size }).to eq([1] * valid.size)
      expect(invalid.map { described_class.parse("/a.jpg #{_1}x").size }).to eq([0] * invalid.size)
    end

    it 'strips every trailing comma of a descriptor-less URL and no more', :aggregate_failures do
      expect(parsed('/a.jpg, /b.jpg 1x')).to eq([['/a.jpg', ''], ['/b.jpg', '1x']])
      expect(parsed(' ,/a.jpg,,, /b.jpg,')).to eq([['/a.jpg', ''], ['/b.jpg', '']])
    end

    it 'drops malformed densities and reads a leading-zero width as decimal', :aggregate_failures do
      expect(parsed('/a.jpg a.5x, /b.jpg -.5x, /c.jpg x, /d.jpg ex')).to eq([])
      expect(described_class.parse('/a.jpg 08w').first.width).to eq(8)
    end

    it 'treats a vertical tab as part of a token, not as whitespace' do
      expect(parsed("/a.jpg 2x\v, /b.jpg 1x")).to eq([['/b.jpg', '1x']])
    end

    it 'parses a realistic multi-kilobyte CDN srcset', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      srcset = (1..90).map do |n|
        "https://cdn.example.com/images/w_#{n * 20},q_80,f_auto/photo-name.jpg #{n * 20}w"
      end.join(', ')
      expect(srcset.bytesize).to be_between(5_000, 10_000)
      expect(described_class.parse(srcset).size).to eq(90)
      expect(described_class.best(described_class.parse(srcset)).width).to eq(1800)
    end

    it 'keeps a width followed by a height' do
      expect(parsed('/a.jpg 100w 50h, /b.jpg 10w')).to eq([['/a.jpg', '100w 50h'], ['/b.jpg', '10w']])
    end

    it 'reads fractional and exponent densities', :aggregate_failures do
      expect(described_class.parse('/a.jpg 1.5x, /b.jpg .5x, /c.jpg 1e1x').map(&:density)).to eq([1.5, 0.5, 10.0])
    end

    it 'does not split on commas inside descriptor parentheses' do
      expect(parsed('/a.jpg (a,b) 1x, /b.jpg 2x')).to eq([['/b.jpg', '2x']])
    end

    it 'does not yield multibyte URLs split' do
      expect(parsed('/ü.jpg 1x')).to eq([['/ü.jpg', '1x']])
    end
  end

  describe 'hostile input' do
    # Work (executed lines and calls) grows at most about as fast as the input, not quadratically.
    def expect_scaling
      growth = LinearWork.growth(900, 3600) do |n|
        string = yield(n)
        -> { described_class.parse(string) }
      end
      expect(growth).to be < 2
    end

    it 'scans trailing commas, digit runs, whitespace and parentheses in linear time', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      expect_scaling { |n| "/a.jpg#{',' * n}" }
      expect_scaling { |n| "/a.jpg #{'9' * n}w" }
      expect_scaling { |n| "/a.jpg #{'9' * n}.#{'9' * n}x" }
      expect_scaling { |n| "/a.jpg#{' ' * n}1x" }
      expect_scaling { |n| "/a.jpg (#{'(' * n}" }
      expect_scaling { |n| '/a.jpg 1x,' * (n / 9) }
    end
  end

  describe '.best' do
    def best(string) = described_class.best(described_class.parse(string))&.url

    it 'prefers the largest width, else the highest density, else the later of equals', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      expect(best('/a.jpg 200w, /b.jpg 800w, /c.jpg 400w')).to eq('/b.jpg')
      expect(best('/a.jpg, /b.jpg 2x, /c.jpg 1.5x')).to eq('/b.jpg')
      expect(best('/a.jpg 200w, /b.jpg 200w')).to eq('/b.jpg')
      expect(best('/a.jpg 2x, /b.jpg 2x, /c.jpg 1x')).to eq('/b.jpg')
      expect(best('/a.jpg 3x, /b.jpg 100w')).to eq('/b.jpg')
      expect(best('/a.jpg 100w, /b.jpg 5000x')).to eq('/a.jpg')
      expect(best('/a.jpg 100w, /b.jpg 5000x, /c.jpg 99w')).to eq('/a.jpg')
      expect(best('')).to be_nil
    end
  end
end
