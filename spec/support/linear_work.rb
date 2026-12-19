# frozen_string_literal: true

# Deterministic "linear on hostile input" guard. It reads no clock budget, so a slow or loaded runner cannot fail a
# spec, and a quadratic regression cannot hide behind a generous one. Three layers, each covering what the others miss:
#
# - {growth}: counts executed Ruby lines and calls, so it covers loops and method-call blowups in Ruby code.
# - Regexp.timeout (tight, applied by {steps}): a regexp scan is one C call that {growth} cannot see, so runtime
#   backtracking is bounded instead. A linear scan of 50k characters takes milliseconds; a quadratic one takes seconds.
# - {assert_linear_regexps}: +Regexp.linear_time?+ statically covers every regexp constant of a module.
module LinearWork
  EVENTS = %i[line call c_call b_call].freeze
  REGEXP_TIMEOUT_SECONDS = 1.0

  module_function

  # @param small [Integer] input size of the baseline run
  # @param large [Integer] input size of the grown run
  # @yieldparam size [Integer] input size to prepare (untraced)
  # @yieldreturn [#call] the work to count; invoked once, traced
  # @return [Float] work growth divided by input growth: ~1 when linear, ~large/small when quadratic
  def growth(small, large)
    steps(yield(large)).fdiv(steps(yield(small))) / large.fdiv(small)
  end

  # @param work [#call]
  # @return [Integer] executed lines and calls of +work+; raises Regexp::TimeoutError on a runaway regexp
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

  # Fails unless every Regexp constant of +mod+ (directly, or inside an Array or Hash constant) is linear-time.
  # A constant that is intentionally non-linear must be named in +except+ with the reason.
  #
  # @param mod [Module]
  # @param except [Hash{Symbol => String}] constant name => reason it may backtrack
  # @return [void]
  def assert_linear_regexps(mod, except: {})
    offenders = mod.constants(false).filter_map do |name|
      next if except.key?(name)

      name unless regexps_in(mod.const_get(name, false)).all? { Regexp.linear_time?(_1) }
    end
    return if offenders.empty?

    raise RSpec::Expectations::ExpectationNotMetError, "#{mod} regexps are not linear-time: #{offenders.join(', ')}"
  end

  def regexps_in(value)
    case value
    when Regexp then [value]
    when Array then value.flat_map { regexps_in(_1) }
    when Hash then (value.keys + value.values).flat_map { regexps_in(_1) }
    else []
    end
  end
end
