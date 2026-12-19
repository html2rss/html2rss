# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Html::SST::Index do
  let(:document) do
    document_for(
      '<html><body><div id="w"><p>Hello <b>big</b> world</p><nav><a href="/n">Nav</a></nav></div></body></html>'
    )
  end
  let(:index) { document.index }
  let(:node) { Html2rss::Html::SST::Node }
  let(:wrapper) { document.root.find { |node| node.attrs.id == 'w' } }
  let(:nav_link) { document.root.find { |node| node.name == :nav }.children.first }

  describe '#parent_of' do
    it 'returns the parent of a child and nil for the root', :aggregate_failures do
      expect(index.parent_of(wrapper).name).to eq(:body)
      expect(index.parent_of(document.root)).to be_nil
    end
  end

  describe '#depth_of' do
    it 'returns the depth from the root and zero for unknown nodes', :aggregate_failures do
      expect(index.depth_of(document.root)).to eq(0)
      expect(index.depth_of(wrapper)).to eq(2)
      expect(index.depth_of(Html2rss::Html::SST::Node.build(name: :span))).to eq(0)
    end
  end

  describe '#ignored_chrome?' do
    it 'flags nodes below an ignored container and not the content beside it', :aggregate_failures do
      expect(index.ignored_chrome?(nav_link)).to be(true)
      expect(index.ignored_chrome?(wrapper)).to be(false)
      expect(index.ignored_chrome?(Html2rss::Html::SST::Node.build(name: :span))).to be(false)
    end
  end

  describe '#peripheral?' do
    it 'flags nodes inside a non-chrome utility landmark only', :aggregate_failures do
      doc = document_for('<html><body><aside><a href="/a">A</a></aside>' \
                         '<nav><a href="/n">N</a></nav><p><a href="/p">P</a></p></body></html>')
      aside_link, nav_link, plain_link = doc.root.find_all(&:link?)

      expect([aside_link, nav_link, plain_link].map { doc.index.peripheral?(_1) }).to eq([true, false, false])
      expect(doc.index.peripheral?(Html2rss::Html::SST::Node.build(name: :span))).to be(false)
    end
  end

  describe '#descendant_of?' do
    it 'is true only for nodes strictly below the ancestor', :aggregate_failures do
      expect(index.descendant_of?(nav_link, wrapper)).to be(true)
      expect(index.descendant_of?(wrapper, wrapper)).to be(false)
      expect(index.descendant_of?(wrapper, nav_link)).to be(false)
    end
  end

  describe '#each_ancestor' do
    it 'yields strict ancestors nearest first, or enumerates without a block', :aggregate_failures do
      names = index.each_ancestor(nav_link).to_a
      expect(names.first).to be(index.parent_of(nav_link))
      expect(names.last).to be(index.root)
      expect(names.size).to be > 2
      expect(index.each_ancestor(index.root).to_a).to eq([])
    end
  end

  describe '.descendant_or_self?' do
    it 'walks parent pointers for indexed nodes, self included', :aggregate_failures do
      allow(index).to receive(:descendant_of?).and_call_original
      expect(described_class.descendant_or_self?(nav_link, wrapper)).to be(true)
      expect(described_class.descendant_or_self?(wrapper, wrapper)).to be(true)
      expect(described_class.descendant_or_self?(wrapper, nav_link)).to be(false)
      expect(index).to have_received(:descendant_of?).twice
    end

    it 'tells identical-looking siblings apart' do
      first, second = document_for('<html><body><p>Same</p><p>Same</p></body></html>').root.find_all { _1.name == :p }
      expect(described_class.descendant_or_self?(first, second)).to be(false)
    end

    it 'scans the subtree for unindexed nodes', :aggregate_failures do
      leaf = node.build(name: :span)
      tree = node.build(name: :div, children: [node.build(name: :p, children: [leaf])])
      expect(described_class.descendant_or_self?(leaf, tree)).to be(true)
      expect(described_class.descendant_or_self?(tree, leaf)).to be(false)
      expect(described_class.descendant_or_self?(node.build(name: :span), tree)).to be(false)
    end
  end

  describe '#parent_until' do
    it 'returns the first node, self included, that satisfies the condition', :aggregate_failures do
      div = ->(node) { node.name == :div }

      expect(index.parent_until(nav_link, div)).to be(wrapper)
      expect(index.parent_until(wrapper, div)).to be(wrapper)
    end

    it 'returns nil when no ancestor before html satisfies the condition' do
      expect(index.parent_until(nav_link, ->(node) { node.name == :table })).to be_nil
    end

    it 'returns nil at a root that has no parent and no html element' do
      body_root = document_for(Nokogiri::HTML5('<html><body><p>x</p></body></html>').at_css('body'))
      paragraph = body_root.root.find { |node| node.name == :p }

      expect(body_root.index.parent_until(paragraph, ->(node) { node.name == :table })).to be_nil
    end

    it 'never climbs to or returns the html element', :aggregate_failures do
      html_node = ->(node) { node.name == :html }

      expect(index.parent_until(nav_link, html_node)).to be_nil
      expect(index.parent_until(document.root, html_node)).to be_nil
    end
  end

  describe '#memo_visible_text' do
    it 'returns the same visible text as the node' do
      expect(index.memo_visible_text(wrapper)).to eq("Hello big world\nNav")
    end

    it 'returns the cached text object on repeated calls' do
      first = index.memo_visible_text(wrapper)

      expect(index.memo_visible_text(wrapper)).to equal(first)
    end
  end

  describe '#memo_run_count' do
    it 'counts alphanumeric words in the visible text' do
      expect(index.memo_run_count(nav_link)).to eq(1)
    end

    it 'ignores punctuation and counts numbers as words' do
      parsed = document_for('<html><body><p>Hello, 42 world!</p></body></html>')
      paragraph = parsed.root.find { |node| node.name == :p }

      expect(parsed.index.memo_run_count(paragraph)).to eq(3)
    end

    it 'counts zero words for a node without visible text' do
      parsed = document_for('<html><body><p></p></body></html>')
      paragraph = parsed.root.find { |node| node.name == :p }

      expect(parsed.index.memo_run_count(paragraph)).to eq(0)
    end

    it 'counts each node once', :aggregate_failures do
      allow(Html2rss::WordCount).to receive(:runs).and_call_original
      expect([index.memo_run_count(nav_link), index.memo_run_count(nav_link)]).to eq([1, 1])
      expect(Html2rss::WordCount).to have_received(:runs).once
    end
  end

  describe '#each_node' do
    it 'walks the tree depth-first starting at the root' do
      expect(index.each_node.first).to be(document.root)
    end

    it 'yields every node of the tree when given a block', :aggregate_failures do
      visited = []
      index.each_node { visited << _1 }

      expect(visited.first).to be(document.root)
      expect(visited).to include(nav_link)
      expect(visited.size).to eq(document.node_count)
    end
  end

  describe '.for_node' do
    it 'binds every node of the document to its index', :aggregate_failures do
      expect(described_class.for_node(document.root)).to be(index)
      expect(described_class.for_node(nav_link)).to be(index)
      expect(described_class.for_node(Html2rss::Html::SST::Node.build(name: :span))).to be_nil
    end
  end

  describe '.for_node!' do
    it 'returns the index of a bound node' do
      expect(described_class.for_node!(nav_link)).to be(index)
    end

    it 'raises the owner contract error for a node without a live index', :aggregate_failures do
      unbound = Html2rss::Html::SST::Node.build(name: :span)

      expect { described_class.for_node!(unbound) }.to raise_error(described_class::InvalidError, /<span>/)
      expect(described_class::InvalidError).to be < Html2rss::ContractError
    end

    it 'raises once the document that held the index has been collected' do
      orphan = orphan_node_for('<html><body><a href="/p">Post</a></body></html>')
      3.times { GC.start }

      expect { described_class.for_node!(orphan) }.to raise_error(described_class::InvalidError, /collected/)
    end
  end

  describe '#node_for' do
    it 'is nil for every node when the tree was built without sources' do
      expect(index.node_for(Nokogiri::HTML5('<p>x</p>').at_css('p'))).to be_nil
    end

    it 'finds the node built from a parsed node, nil for a dropped or foreign one', :aggregate_failures do
      parsed = Nokogiri::HTML5('<html><body><div id="w"><p>x</p><script>y</script></div></body></html>')
      tracked = Html2rss::Html::SST::Normalizer.call(parsed, vocabulary: all_scope, items: true)

      found = %w[#w p script].map { tracked.index.node_for(parsed.at_css(_1))&.name }

      expect(found).to eq([:div, :p, nil])
      expect(tracked.index.node_for(Nokogiri::HTML5('<p>x</p>').at_css('p'))).to be_nil
    end
  end
end
