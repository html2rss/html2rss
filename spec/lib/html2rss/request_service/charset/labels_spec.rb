# frozen_string_literal: true

require 'spec_helper'
require 'yaml'

RSpec.describe Html2rss::RequestService::Charset::Labels do
  describe '.[]' do
    let(:expected) { YAML.load_file(fixture) }
    let(:fixture) { File.expand_path('../../../../fixtures/whatwg_encoding_labels.yml', __dir__) }

    YAML.load_file(File.expand_path('../../../../fixtures/whatwg_encoding_labels.yml', __dir__)).each do |label, name|
      it("resolves #{label} to #{name}") { expect(described_class[label]).to eq(name) }
    end

    it 'resolves exactly the encoding_rs label set', :aggregate_failures do
      expect(described_class::ALL).to eq(expected)
      expect(described_class::BY_ENCODING.size).to eq(40)
    end

    it 'trims ASCII whitespace and lowercases ASCII letters', :aggregate_failures do
      expect(described_class[" \t\n\f\rLaTiN1 \t\n\f\r"]).to eq('windows-1252')
      expect(described_class['SHIFT_JIS']).to eq('Shift_JIS')
    end

    it 'keeps whitespace the Encoding Standard does not trim', :aggregate_failures do
      expect(described_class["\vlatin1"]).to be_nil
      expect(described_class["latin1\xC2\xA0"]).to be_nil
      expect(described_class['lat in1']).to be_nil
      expect(described_class["\xFFlatin1"]).to be_nil
    end

    it 'returns nil for unknown, blank and nil labels', :aggregate_failures do
      %w[utf-7 cp950 utf-32 x-nonsense].each { |label| expect(described_class[label]).to be_nil }
      expect(described_class['   ']).to be_nil
      expect(described_class[nil]).to be_nil
    end
  end

  describe '.normalize' do
    it 'returns an empty string for nil' do
      expect(described_class.normalize(nil)).to eq('')
    end

    it 'returns an empty string for a blank label' do
      expect(described_class.normalize(" \t ")).to eq('')
    end

    it 'reads the label as bytes, so invalid UTF-8 does not raise' do
      expect(described_class.normalize("\xFFLATIN1")).to eq("\xFFlatin1".b)
    end

    it 'keeps inner whitespace' do
      expect(described_class.normalize(" A B\t")).to eq('a b')
    end
  end
end
