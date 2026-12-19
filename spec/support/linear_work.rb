# frozen_string_literal: true

# Deterministic "linear on hostile input" guard. Counts executed Ruby lines and method calls instead of reading a
# clock, so a slow or loaded runner cannot fail a spec and a quadratic regression cannot hide behind a generous
# budget. A Regexp timeout bounds catastrophic backtracking, which executes no Ruby lines.
module LinearWork
  EVENTS = %i[line call c_call b_call].freeze
  REGEXP_TIMEOUT_SECONDS = 5

  module_function

  # @param small [Integer] input size of the baseline run
  # @param large [Integer] input size of the grown run
  # @yieldparam size [Integer] input size to prepare (untraced)
  # @yieldreturn [#call] the work to count; invoked once, traced
  # @return [Float] work growth divided by input growth: ~1 when linear, ~large/small when quadratic
  def growth(small, large)
    steps(yield(large)).fdiv(steps(yield(small))) / large.fdiv(small)
  end

  def steps(work)
    count = 0
    trace = TracePoint.new(*EVENTS) { count += 1 }
    previous = Regexp.timeout
    Regexp.timeout = REGEXP_TIMEOUT_SECONDS
    begin
      trace.enable(target_thread: Thread.current) { work.call }
    ensure
      Regexp.timeout = previous
    end
    count
  end
end
