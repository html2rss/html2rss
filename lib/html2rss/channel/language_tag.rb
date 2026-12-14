# frozen_string_literal: true

module Html2rss
  class Channel
    ##
    # Normalizes a page-stated locale (+og:locale+ +en_US+, JSON-LD +inLanguage+ +deu+) to a BCP 47 tag with a
    # two-letter primary language where ISO 639-1 has one.
    module LanguageTag
      # ISO 639-2 (bibliographic and terminology) codes to ISO 639-1.
      TWO_LETTER_CODES = {
        'afr' => 'af', 'alb' => 'sq', 'amh' => 'am', 'ara' => 'ar', 'arm' => 'hy', 'aze' => 'az', 'baq' => 'eu',
        'bel' => 'be', 'ben' => 'bn', 'bos' => 'bs', 'bul' => 'bg', 'bur' => 'my', 'cat' => 'ca', 'ces' => 'cs',
        'chi' => 'zh', 'cym' => 'cy', 'cze' => 'cs', 'dan' => 'da', 'deu' => 'de', 'dut' => 'nl', 'ell' => 'el',
        'eng' => 'en', 'epo' => 'eo', 'est' => 'et', 'eus' => 'eu', 'fao' => 'fo', 'fas' => 'fa', 'fin' => 'fi',
        'fra' => 'fr', 'fre' => 'fr', 'geo' => 'ka', 'ger' => 'de', 'gle' => 'ga', 'glg' => 'gl', 'gre' => 'el',
        'guj' => 'gu', 'hau' => 'ha', 'heb' => 'he', 'hin' => 'hi', 'hrv' => 'hr', 'hun' => 'hu', 'hye' => 'hy',
        'ibo' => 'ig', 'ice' => 'is', 'ind' => 'id', 'isl' => 'is', 'ita' => 'it', 'jav' => 'jv', 'jpn' => 'ja',
        'kan' => 'kn', 'kat' => 'ka', 'kaz' => 'kk', 'khm' => 'km', 'kor' => 'ko', 'lao' => 'lo', 'lat' => 'la',
        'lav' => 'lv', 'lit' => 'lt', 'ltz' => 'lb', 'mac' => 'mk', 'mal' => 'ml', 'mar' => 'mr', 'may' => 'ms',
        'mkd' => 'mk', 'mlt' => 'mt', 'mon' => 'mn', 'msa' => 'ms', 'mya' => 'my', 'nep' => 'ne', 'nld' => 'nl',
        'nno' => 'nn', 'nob' => 'nb', 'nor' => 'no', 'pan' => 'pa', 'per' => 'fa', 'pol' => 'pl', 'por' => 'pt',
        'ron' => 'ro', 'rum' => 'ro', 'rus' => 'ru', 'sin' => 'si', 'slk' => 'sk', 'slo' => 'sk', 'slv' => 'sl',
        'som' => 'so', 'spa' => 'es', 'sqi' => 'sq', 'srp' => 'sr', 'swa' => 'sw', 'swe' => 'sv', 'tam' => 'ta',
        'tel' => 'te', 'tgl' => 'tl', 'tha' => 'th', 'tur' => 'tr', 'ukr' => 'uk', 'urd' => 'ur', 'uzb' => 'uz',
        'vie' => 'vi', 'wel' => 'cy', 'xho' => 'xh', 'yor' => 'yo', 'zho' => 'zh', 'zul' => 'zu'
      }.freeze
      private_constant :TWO_LETTER_CODES

      class << self
        # @param value [String, nil] a locale such as +en_US+, +fr-CA+ or +deu+
        # @return [String, nil] the tag with a lowercased primary language, or nil when it names none
        def normalize(value)
          primary, *rest = value.to_s.strip.tr('_', '-').split('-')
          return unless primary&.match?(/\A[a-z]{2,3}\z/i)

          primary = primary.downcase
          [TWO_LETTER_CODES.fetch(primary, primary), *rest].join('-')
        end
      end
    end
  end
end
