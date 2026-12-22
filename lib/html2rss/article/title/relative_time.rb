# frozen_string_literal: true

module Html2rss
  class Article
    module Title
      ##
      # The relative-time phrase of a teaser (+5 minutes ago+, +vor 3 Stunden+, +il y a 10 minutes+, +hace 2 horas+):
      # an amount and a unit, the ago-word on the side the language puts it. The phrase is no title text and, with
      # no calendar day in it, no date either: {Title.compose} drops it where it opens a kicker or a headline.
      module RelativeTime
        # Time units of the ago-after form.
        UNITS = 'seconds?|minutes?|mins?|hours?|hrs?|days?|weeks?'
        # Time units of the German, French and Spanish ago-before forms.
        OTHER_UNITS = 'sekunden?|minuten?|stunden?|tagen?|secondes?|minutes?|heures?|jours?|' \
                      'segundos?|minutos?|horas?|d[ií]as?'

        # @param amount [String] the pattern of the amount in the ago-after form
        # @return [Regexp] the phrase
        def self.phrase(amount) = /#{amount}\s*(?:#{UNITS})\s+ago|(?:vor|il\s+y\s+a|hace)\s+\d+\s*(?:#{OTHER_UNITS})/i
        private_class_method :phrase

        # A kicker may lack the amount: some pages fill it in with script, leaving +minutes ago+ in the markup.
        # Only a phrase that ends the kicker or meets a separator is noise.
        NOISE = /#{phrase('\\d*')}(?=[[:space:]]*(?:#{SEPARATOR_MARK}|\z))/
        # A phrase with an amount opening a headline, set off by a separator: +5 minutes ago: Headline+; a
        # headline running on (+5 years ago I left+) is text.
        LEADING = /\A#{phrase('\\d+')}[[:space:]]*#{SEPARATOR_MARK}[[:space:]]*/
      end
    end
  end
end
