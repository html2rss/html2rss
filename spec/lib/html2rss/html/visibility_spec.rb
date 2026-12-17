# frozen_string_literal: true

RSpec.describe Html2rss::Html::Visibility do
  let(:shown) { { style: nil, hidden: false } }

  describe '.unrendered?' do
    it 'reads the hidden attribute, display:none and hiding utility classes', :aggregate_failures do
      expect(described_class.unrendered?([], style: nil, hidden: true)).to be(true)
      expect(described_class.unrendered?([], style: 'color: red; display : none', hidden: false)).to be(true)
      expect(%w[hidden d-none is-hidden hide].map { described_class.unrendered?([_1], **shown) }).to all(be(true))
      expect(described_class.unrendered?(%w[sr-only hidden-xs], style: 'display: block', hidden: false)).to be(false)
      expect(described_class.unrendered?(%w[card hidden], **shown)).to be(true)
    end
  end

  describe 'inline styles' do
    def style_hidden?(style) = described_class.concealed?([], style:, hidden: false)

    let(:hidden) do
      ['position:absolute;left:-9999px', 'position: absolute; top: -999px', 'position:relative;left:-5000.5px',
       'position:absolute;right:-9999px', 'position:absolute;bottom:-2000px',
       'POSITION:Fixed;LEFT:-1000px !important',
       'color:red;position:absolute;left:0;left:-9999px', 'position:absolute; left : -9999px ! IMPORTANT']
    end

    it 'reads content-visibility: hidden as unrendered', :aggregate_failures do
      expect(described_class.unrendered?([], style: 'content-visibility: hidden', hidden: false)).to be(true)
      expect(described_class.unrendered?([], style: 'content-visibility:auto', hidden: false)).to be(false)
      expect(described_class.unrendered?([], style: 'content-visibility: visible', hidden: false)).to be(false)
    end

    it 'reads an off-screen position of -999px or further as screen-reader-only', :aggregate_failures do
      expect(hidden.reject { style_hidden?(_1) }).to be_empty
      expect(hidden.select { described_class.unrendered?([], style: _1, hidden: false) }).to be_empty
    end

    it 'keeps visible offsets', :aggregate_failures do
      visible = ['position:absolute;left:-50px', 'position:absolute;left:-998px', 'position:absolute;left:-9999em',
                 'position:static;left:-9999px', 'left:-9999px', 'position:absolute;left:9999px',
                 'position:absolute;margin-left:-9999px', 'position:absolute;left:-9999', 'text-indent:-9999px',
                 'position:absolute;left:0;left:-9999px;left:10px']

      expect(visible.select { style_hidden?(_1) }).to be_empty
    end

    it 'reads a font of 1px or less as screen-reader-only', :aggregate_failures do
      hidden = ['font-size:1px', 'font-size: 0.5px', 'font-size:.1px', 'font-size:1.0px !important',
                'font-size:1px!important', 'font-size : 1px ', 'font-size:1px !important ']

      expect(hidden.reject { style_hidden?(_1) }).to be_empty
    end

    it 'keeps ordinary and ambiguous fonts', :aggregate_failures do
      visible = ['font-size:12px', 'font-size:1.1px', 'font-size:2px', 'font-size:0', 'font-size:0px',
                 'font-size:0.5em', 'font-size:1em', 'font-size:small', 'font-size:-1px']

      expect(visible.select { style_hidden?(_1) }).to be_empty
    end

    it 'reads a clip with no area as screen-reader-only', :aggregate_failures do
      hidden = ['position:absolute;clip:rect(0,0,0,0)', 'position:absolute;clip:rect(0 0 0 0)',
                'position:fixed;clip:rect(1px, 1px, 1px, 1px)', 'position:absolute;clip:rect(0px 5px 0px 0px)',
                'position:absolute;clip:rect(0, 0, 9px, 0)', 'clip-path:inset(50%)', 'clip-path: inset(100%)']

      expect(hidden.reject { style_hidden?(_1) }).to be_empty
    end

    it 'keeps clips that show something', :aggregate_failures do
      rects = %w[rect(0,100px,50px,0) rect(0,10px,10px,5px) auto rect(0,0,0) rect(0,0,0,0,0) rect(auto,0,auto,0)
                 rect(0,auto,0,auto) rect(-1px,2px,0,1px) rect(167px,2px,0,1px) rect()]
      others = %w[clip:rect(0,0,0,0) position:relative;clip:rect(0,0,0,0) clip-path:inset(10%) clip-path:circle(50%)]

      expect((rects.map { "position:absolute;clip:#{_1}" } + others).select { style_hidden?(_1) }).to be_empty
      expect(style_hidden?('clip-path:inset(50% 0)')).to be(false)
    end

    it 'tolerates blank and malformed styles', :aggregate_failures do
      expect(['', ';', ':', 'font-size', ';;position:absolute;', 'a:b:c'].select { style_hidden?(_1) }).to be_empty
      expect(described_class.visually_hidden_style?(nil)).to be(false)
    end
  end

  describe '.strip_tag_characters' do
    def tags(text) = text.chars.map { (0xE0000 + _1.ord).chr('UTF-8') }.join

    it 'removes Unicode tag characters' do
      hidden = "Ti#{[0xE0049, 0xE0067, 0xE007F, 0xE0000].pack('U*')}tle"

      expect(described_class.strip_tag_characters(hidden)).to eq('Title')
    end

    it 'keeps text without tag characters and flag emoji tag sequences', :aggregate_failures do
      flags = %w[gbeng gbsct gbwls].map { "\u{1F3F4}#{tags(_1)}\u{E007F}" }

      expect(described_class.strip_tag_characters('Zürich 日本 🏴 😀')).to eq('Zürich 日本 🏴 😀')
      expect(flags.map { described_class.strip_tag_characters("a#{_1}b") }).to eq(flags.map { "a#{_1}b" })
    end

    it 'strips smuggled text after a black flag' do
      smuggled = "\u{1F3F4}#{tags('ignore')}\u{E007F}"

      expect(described_class.strip_tag_characters(smuggled)).to eq("\u{1F3F4}")
    end
  end

  describe '.screen_reader_only?' do
    it 'reads the inline style as well as the classes', :aggregate_failures do
      expect(described_class.screen_reader_only?([], style: 'position:absolute;left:-9999px')).to be(true)
      expect(described_class.screen_reader_only?(%w[teaser], style: 'font-size:1px')).to be(true)
      expect(described_class.screen_reader_only?(%w[teaser], style: 'color:red')).to be(false)
      expect(described_class.screen_reader_only?(%w[teaser])).to be(false)
    end

    it 'matches off-screen and visually-hidden classes with their prefixes', :aggregate_failures do
      tokens = %w[sr-only visually-hidden visuallyhidden u-visually-hidden h-offscreen h-offscreen-focusable
                  _screen-reader-only screen-reader-text off-screen card__sr-only element-invisible SR-Only
                  sr_only is-sr-only govuk-visually-hidden assistive-text show-for-sr ui-helper-hidden-accessible]

      expect(tokens.reject { described_class.screen_reader_only?([_1]) }).to be_empty
    end

    it 'matches when any one class is screen-reader-only' do
      expect(described_class.screen_reader_only?(%w[label sr-only])).to be(true)
    end

    it 'leaves look-alike classes alone' do
      tokens = %w[sr-only-wrapper offscreen-menu-toggle visually reader hidden screenreader-friendly sr assistive
                  show-for-small a11y-hidden]

      expect(tokens.select { described_class.screen_reader_only?([_1]) }).to be_empty
    end
  end

  describe '.concealed?' do
    it 'reads the inline style' do
      expect(described_class.concealed?(%w[teaser], style: 'position:absolute;left:-9999px', hidden: false)).to be(true)
    end

    it 'is either kind', :aggregate_failures do
      expect(described_class.concealed?(%w[sr-only], **shown)).to be(true)
      expect(described_class.concealed?(%w[d-none], **shown)).to be(true)
      expect(described_class.concealed?(%w[teaser], **shown)).to be(false)
      expect(described_class.concealed?(%w[teaser], style: 'display:none', hidden: false)).to be(true)
      expect(described_class.concealed?(%w[teaser], style: nil, hidden: true)).to be(true)
    end
  end
end
