# frozen_string_literal: true

RSpec.describe Html2rss::Curation::DomOutline do
  let(:rows) do
    lambda do |count, tag: 'div', css: 'row', text: 'Row'|
      (1..count).map { |i| "<#{tag} class='#{css}'><a href='/r/#{i}'>#{text} #{i}</a></#{tag}>" }.join
    end
  end

  let(:long_group) do
    lambda do |i|
      long = 'x' * 75
      "<div class='group-#{i}'><a href='/#{long}'>#{long}</a></div>" * 2
    end
  end

  describe '.call' do
    it 'lists repeated containers best first with count, sample and href', :aggregate_failures do
      html = "<body>#{rows.call(3, css: 'entry-header')}<p>Once</p>#{rows.call(2, tag: 'li', css: 'tag')}</body>"

      expect(described_class.call(html)).to start_with(
        { selector: 'div.entry-header', count: 3, sample: 'Row 1', href: '/r/1' },
        { selector: 'li.tag', count: 2, sample: 'Row 1', href: '/r/1' }
      )
    end

    it 'ranks containers with a link ahead of larger link-free ones' do
      html = "<body>#{rows.call(2, css: 'card')}#{'<p class="note">x</p>' * 5}</body>"

      expect(described_class.call(html).map { _1[:selector] }.first(2)).to eq(%w[div.card p.note])
    end

    it 'omits href when the container has no link and keeps only plain class tokens', :aggregate_failures do
      html = "<body>#{'<p class="note md:flex">x</p>' * 2}</body>"

      expect(described_class.call(html)).to eq([{ selector: 'p.note', count: 2, sample: 'x' }])
    end

    it 'skips generic tags and unrepeated nodes' do
      expect(described_class.call("<body><span>a</span><span>a</span><div class='solo'>x</div></body>")).to eq([])
    end

    it 'truncates samples and hrefs to 80 characters', :aggregate_failures do
      long = 'w' * 200
      html = "<body>#{"<div class='c'><a href='/#{long}'>#{long}</a></div>" * 2}</body>"
      entry = described_class.call(html).first

      expect(entry[:sample].size).to eq(80)
      expect(entry[:href].size).to eq(80)
    end

    it 'lists exactly 20 of 25 repeated groups when they fit the size cap' do
      html = "<body>#{(1..25).map { |i| rows.call(2, css: "g-#{i}") }.join}</body>"

      expect(described_class.call(html).size).to eq(20)
    end

    it 'caps the candidates at 20 and the serialized size at 4 KB', :aggregate_failures do
      html = "<body>#{(1..40).map { |i| long_group.call(i) }.join}</body>"
      outline = described_class.call(html)

      expect(outline.size).to be_between(5, 19)
      expect(JSON.generate(outline).bytesize).to be <= 4096
      expect(outline.first[:selector]).to eq('div.group-1')
    end

    it 'orders by repeat count, then selector, and names classes alphabetically', :aggregate_failures do
      html = "<body><p class='b a'>x</p><p class='b a'>x</p><p class='z'>y</p><p class='z'>y</p><p class='z'>y</p>" \
             "<p class='m'>y</p><p class='m'>y</p></body>"

      expect(described_class.call(html).map { _1[:selector] }).to eq(%w[p.z p.a.b p.m])
    end

    it 'collapses whitespace and trims the sample', :aggregate_failures do
      html = "<body>#{"<p class='c'>  one \n\n  two  </p>" * 2}</body>"

      expect(described_class.call(html).first[:sample]).to eq('one two')
    end

    it 'ranks page content ahead of larger nav and footer lists', :aggregate_failures do
      html = "<body><nav>#{rows.call(8, tag: 'li', css: 'menu-item')}</nav><main>#{rows.call(5, css: 'entry-header')}" \
             "</main><footer>#{rows.call(3, css: 'legal')}</footer></body>"
      selectors = described_class.call(html).map { _1[:selector] }

      expect(selectors).to eq(%w[div.entry-header li.menu-item div.legal])
    end

    it 'returns nothing for a body above the size cap' do
      body = "<body>#{rows.call(2)}#{' ' * described_class::MAX_BODY_BYTES}</body>"

      expect(described_class.call(body)).to eq([])
    end

    it 'outlines a body at the size cap' do
      body = "<body>#{rows.call(2)}</body>"
      body += ' ' * (described_class::MAX_BODY_BYTES - body.bytesize)

      expect(described_class.call(body).size).to eq(1)
    end

    it 'flattens a nested-block sample to one line', :aggregate_failures do
      html = "<body>#{'<div class="r"><p>one</p><p>two</p><ul><li>a</li></ul></div>' * 2}</body>"
      sample = described_class.call(html).find { _1[:selector] == 'div.r' }[:sample]

      expect(sample).not_to match(/\s{2}|\n/)
      expect(sample).to eq('one two - a')
    end

    it 'gives a repeated node without text an empty sample' do
      html = "<body>#{"<div class='pic'><img src='/a.png'></div>" * 2}</body>"

      expect(described_class.call(html)).to eq([{ selector: 'div.pic', count: 2, sample: '' }])
    end

    it 'returns nothing for a blank page' do
      expect(described_class.call('')).to eq([])
    end
  end

  describe '.for_response' do
    let(:response) { page_response("<html><body>#{rows.call(2)}</body></html>") }

    it 'outlines an HTML page only when the run was empty', :aggregate_failures do
      expect(described_class.for_response(response, empty: true).first).to include(selector: 'div.row')
      expect(described_class.for_response(response, empty: false)).to eq([])
    end

    it 'returns nothing for a page that is not HTML' do
      json = page_response("<body>#{rows.call(2)}</body>", content_type: 'application/json')

      expect(described_class.for_response(json, empty: true)).to eq([])
    end
  end
end
