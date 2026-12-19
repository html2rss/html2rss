# frozen_string_literal: true

require 'json'

RSpec.describe Html2rss::MimeType do
  wpt = File.expand_path('../../fixtures/wpt/mimesniff', __dir__)
  cases = %w[mime-types generated-mime-types].to_h do |name|
    [name, JSON.parse(File.read(File.join(wpt, "#{name}.json"), encoding: Encoding::UTF_8)).grep(Hash)]
  end

  cases.each do |name, entries|
    describe ".parse against WPT #{name}.json" do
      entries.each do |entry|
        it "serializes #{entry['input'].inspect} as #{entry['output'].inspect}" do
          parsed = described_class.parse(entry['input'])
          expect(parsed&.to_s).to eq(entry['output'])
        end
      end
    end
  end

  describe '.parse against the WPT charset expectations' do
    cases.fetch('mime-types').select { |entry| entry.key?('encoding') }.each do |entry|
      it "reads #{entry['input'].inspect} as #{entry['encoding'].inspect}" do
        label = described_class.parse(entry['input'])&.parameter('charset')
        expect(Html2rss::RequestService::Charset::Labels[label]).to eq(entry['encoding'])
      end
    end
  end

  describe '.parse' do
    it 'splits type, subtype and parameters', :aggregate_failures do
      mime = described_class.parse(%(Text/HTML; Charset="UTF-8"; x=y))
      expect([mime.subtype, mime.essence]).to eq(%w[html text/html])
      expect([mime.parameter('charset'), mime.parameter('x')]).to eq(%w[UTF-8 y])
    end

    it 'is nil for nil, empty and slashless input', :aggregate_failures do
      expect(described_class.parse(nil)).to be_nil
      expect(described_class.parse('')).to be_nil
      expect(described_class.parse('texthtml')).to be_nil
    end

    it 'reads bytes of a binary header as Latin-1' do
      expect(described_class.parse(+"text/html;x=\xE9".b).parameter('x')).to eq('é')
    end
  end

  describe '.essence' do
    it 'drops parameters and folds case' do
      expect(described_class.essence('Application/Atom+xml; charset=utf-8')).to eq('application/atom+xml')
    end
  end

  describe 'predicates' do
    it 'names HTML, XML and JSON types', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      expect(described_class.parse('text/html')).to be_html
      expect(described_class.parse('application/xhtml+xml')).to be_html
      expect(described_class.parse('text/xml')).to be_xml
      expect(described_class.parse('application/rss+xml')).to be_xml
      expect(described_class.parse('application/feed+json')).to be_json
      expect(described_class.parse('text/json')).to be_json
      expect(described_class.parse('text/plain')).not_to be_json
    end

    it 'serializes lowercase names and quotes values that are not tokens', :aggregate_failures do
      expect(described_class.parse('TEXT/html;a=b').to_s).to eq(described_class.parse('text/html; A=b').to_s)
      expect(described_class.parse('text/html;a="b c"').to_s).to eq('text/html;a="b c"')
    end
  end
end
