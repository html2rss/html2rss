# frozen_string_literal: true

require 'support/linear_work'

RSpec.describe Html2rss::Html::Visibility do
  let(:shown) { { style: nil, hidden: false } }

  # Concealed for screen readers only: a sighted reader still sees nothing, though the element is rendered.
  def screen_reader_only?(class_names, style: nil, leaf: false)
    described_class.concealed?(class_names, style:, hidden: false, leaf:) &&
      !described_class.unrendered?(class_names, style:, hidden: false)
  end

  it 'keeps every regexp constant linear-time' do
    expect { LinearWork.assert_linear_regexps(described_class) }.not_to raise_error
  end

  describe '.unrendered?' do
    it 'reads the hidden attribute, display:none and hiding utility classes', :aggregate_failures do
      expect(described_class.unrendered?([], style: nil, hidden: true)).to be(true)
      expect(described_class.unrendered?([], style: 'color: red; display : none', hidden: false)).to be(true)
      expect(%w[hidden d-none is-hidden hide].map { described_class.unrendered?([_1], **shown) }).to all(be(true))
      expect(described_class.unrendered?(%w[sr-only hidden-xs], style: 'display: block', hidden: false)).to be(false)
      expect(described_class.unrendered?(%w[card hidden], **shown)).to be(true)
    end

    it 'does not hide an element a responsive display utility shows at a breakpoint', :aggregate_failures do
      [%w[d-none d-md-block], %w[hidden md:block], %w[hide lg:inline-flex], %w[d-none d-xl-grid],
       %w[hidden 2xl:contents]].each do |classes|
        expect(described_class.unrendered?(classes, **shown)).to be(false)
        expect(described_class.concealed?(classes, **shown)).to be(false)
      end
    end

    it 'still hides when the co-class is not a responsive display', :aggregate_failures do
      [%w[hidden md:hidden], %w[d-none d-md-none], %w[hidden block], %w[hidden md:text-center]].each do |classes|
        expect(described_class.unrendered?(classes, **shown)).to be(true)
      end
    end
  end

  describe 'inline styles' do
    def style_hidden?(style, leaf: false) = described_class.concealed?([], style:, hidden: false, leaf:)

    let(:hidden) do
      ['position:absolute;left:-9999px', 'position: absolute; top: -999px', 'position:fixed;left:-5000.5px',
       'POSITION:Fixed;LEFT:-1000px !important',
       'color:red;position:absolute;left:0;left:-9999px', 'position:absolute; left : -9999px ! IMPORTANT']
    end

    let(:visible) do
      ['position:absolute;left:-50px', 'position:absolute;left:-998px', 'position:absolute;left:-9999em',
       'position:static;left:-9999px', 'left:-9999px', 'position:absolute;left:9999px',
       'position:absolute;margin-left:-9999px', 'position:absolute;left:-9999', 'text-indent:-9999px',
       'position:absolute;left:0;left:-9999px;left:10px', 'position:relative;left:-2000px',
       'position:relative;top:-9999px', 'position:absolute;right:-9999px', 'position:absolute;bottom:-2000px',
       'position:sticky;left:-9999px']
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

    it 'keeps visible offsets, on a leaf too', :aggregate_failures do
      expect(visible.select { style_hidden?(_1, leaf: true) }).to be_empty
      expect(visible.select { style_hidden?(_1) }).to be_empty
    end

    it 'reads a font of 1px or less on a leaf as screen-reader-only', :aggregate_failures do
      hidden = ['font-size:1px', 'font-size: 0.5px', 'font-size:.1px', 'font-size:1.0px !important',
                'font-size:1px!important', 'font-size : 1px ', 'font-size:1px !important ']

      expect(hidden.reject { style_hidden?(_1, leaf: true) }).to be_empty
    end

    it 'keeps a tiny font on a container, a spacer hack whose children set their own size', :aggregate_failures do
      expect(described_class.concealed?([], style: 'font-size:1px', hidden: false)).to be(false)
      expect(screen_reader_only?([], style: 'font-size:1px')).to be(false)
      expect(style_hidden?('font-size:1px')).to be(false)
      expect(style_hidden?('font-size:1px', leaf: false)).to be(false)
    end

    it 'keeps ordinary and ambiguous fonts', :aggregate_failures do
      visible = ['font-size:12px', 'font-size:1.1px', 'font-size:2px', 'font-size:0', 'font-size:0px',
                 'font-size:0.5em', 'font-size:1em', 'font-size:small', 'font-size:-1px']

      expect(visible.select { style_hidden?(_1, leaf: true) }).to be_empty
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
      expect(style_hidden?(nil)).to be(false)
    end
  end

  describe 'hostile input' do
    def style_hidden?(style, leaf: false) = described_class.concealed?([], style:, hidden: false, leaf:)

    def zeros_style(count) = "position:absolute;left:0#{'00' * count}x;font-size:0#{'00' * count}x"

    it 'reads a long run of zeros in linear time', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      growth = LinearWork.growth(12_000, 50_000) do |count|
        style = zeros_style(count)
        -> { style_hidden?(style, leaf: true) }
      end

      expect(growth).to be < 2
      expect(style_hidden?(zeros_style(50_000), leaf: true)).to be(false)
    end
  end

  describe 'screen-reader-only classes and styles' do
    it 'reads the inline style as well as the classes', :aggregate_failures do
      expect(screen_reader_only?([], style: 'position:absolute;left:-9999px')).to be(true)
      expect(screen_reader_only?(%w[teaser], style: 'font-size:1px', leaf: true)).to be(true)
      expect(screen_reader_only?(%w[teaser], style: 'color:red')).to be(false)
      expect(screen_reader_only?(%w[teaser])).to be(false)
      expect(screen_reader_only?(%w[teaser], style: 'font-size:1px')).to be(false)
    end

    it 'matches off-screen and visually-hidden classes with their prefixes', :aggregate_failures do
      tokens = %w[sr-only visually-hidden visuallyhidden u-visually-hidden h-offscreen h-offscreen-focusable
                  _screen-reader-only screen-reader-text off-screen card__sr-only element-invisible SR-Only
                  sr_only is-sr-only govuk-visually-hidden assistive-text show-for-sr ui-helper-hidden-accessible]

      expect(tokens.reject { screen_reader_only?([_1]) }).to be_empty
    end

    it 'matches when any one class is screen-reader-only' do
      expect(screen_reader_only?(%w[label sr-only])).to be(true)
    end

    it 'leaves look-alike classes alone' do
      tokens = %w[sr-only-wrapper offscreen-menu-toggle visually reader hidden screenreader-friendly sr assistive
                  show-for-small a11y-hidden]

      expect(tokens.select { screen_reader_only?([_1]) }).to be_empty
    end
  end

  describe '.concealed?' do
    it 'reads a tiny font on a leaf only', :aggregate_failures do
      expect(described_class.concealed?(%w[teaser], style: 'font-size:1px', hidden: false)).to be(false)
      expect(described_class.concealed?(%w[teaser], style: 'font-size:1px', hidden: false, leaf: true)).to be(true)
    end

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
