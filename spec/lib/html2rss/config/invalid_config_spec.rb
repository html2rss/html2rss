# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::Config::InvalidConfig do
  let(:issue) { Html2rss::Config::ValidationIssue.new(path: %i[channel url], code: :missing_key, message: 'is missing') }

  describe '#issues' do
    it 'returns the given validation entries' do
      expect(described_class.new('Invalid configuration', issues: [issue]).issues).to eq([issue])
    end

    it 'reports a load failure as one parse issue carrying the message', :aggregate_failures do
      issues = described_class.new('YAML could not be parsed').issues

      expect(issues.map(&:to_h)).to eq(
        [{ path: %i[parse], code: :parse, message: 'YAML could not be parsed', expected: nil, actual: nil }]
      )
    end

    it 'keeps an explicitly empty issue list' do
      expect(described_class.new('x', issues: []).issues).to eq([])
    end
  end

  describe '#diagnostics' do
    it 'exposes the issues in wire shape' do
      expect(described_class.new('x', issues: [issue]).diagnostics).to eq(issues: [issue.to_h])
    end

    it 'keeps the attempt diagnostics next to the issues' do
      error = described_class.new('x', issues: [issue])
      error.attempts = [{ strategy: :default }]

      expect(error.diagnostics).to eq(strategy_attempts: [{ strategy: :default }], issues: [issue.to_h])
    end
  end

  describe '#initialize' do
    it 'keeps the message and the issues', :aggregate_failures do
      error = described_class.new('Invalid configuration', issues: [issue])

      expect(error.message).to eq('Invalid configuration')
      expect(error.issues).to eq([issue])
    end

    it 'defaults to the class name as message without arguments', :aggregate_failures do
      error = described_class.new

      expect(error.message).to eq(described_class.name)
      expect(error.issues.first.message).to eq(described_class.name)
    end
  end

  describe '#kind' do
    it 'is :config' do
      expect(described_class.new('x').kind).to be(:config)
    end
  end
end
