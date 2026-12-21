# frozen_string_literal: true

RSpec.describe Html2rss::AutoSource::LinkDestination::RepeatedLabels do
  let(:link) { ->(href, text) { %(<a href="#{href}">#{text}</a>) } }
  let(:document) do
    lambda do |*parts|
      hold_document(Html2rss::Html::SST::Normalizer.call("<main>#{parts.join}</main>", vocabulary: all_scope))
    end
  end
  let(:labels) { ->(doc) { described_class.new(doc.root, page_resolver) } }

  describe '#repeated?' do
    it 'is true for a label that names three destinations, however it is spaced' do
      doc = document.call(link.call('/a', 'Open  it'), link.call('/b', "Open\nit"), link.call('/c', 'Open it'))

      expect(labels.call(doc)).to be_repeated('Open it')
    end

    it 'is false for a label that names two destinations or one destination twice', :aggregate_failures do
      doc = document.call(link.call('/a', 'Open it'), link.call('/b', 'Open it'), link.call('/c', 'Same'),
                          link.call('/c', 'Same'), link.call('/c#top', 'Same'))

      expect(labels.call(doc)).not_to be_repeated('Open it')
      expect(labels.call(doc)).not_to be_repeated('Same')
    end

    it 'is false for blank text and an unknown label', :aggregate_failures do
      read = labels.call(document.call(link.call('/a', 'Open it')))

      expect(read).not_to be_repeated(' ')
      expect(read).not_to be_repeated(nil)
      expect(read).not_to be_repeated('Other')
    end
  end

  describe '#count_in' do
    it 'counts the links of the label inside a group' do
      doc = document.call('<div id="group">', link.call('/a', 'Open it'), link.call('/b', 'Open it'),
                          link.call('/c', 'Else'), '</div>', link.call('/d', 'Open it'))
      group = doc.root.find { _1.attrs.id == 'group' }

      expect(labels.call(doc).count_in(group, 'Open it')).to eq(2)
    end
  end
end
