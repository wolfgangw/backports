# frozen_string_literal: true
require_relative 'timing'

module DcpInspect
  module Inspection
    # MainSubtitle carries open captions as well as subtitles (SMPTE RDD 52),
    # so the CPL cannot tell them apart. Captions describe sound between
    # delimiters, e.g. "[door slams]", "(door slams)" or "/door slams/"; their
    # share of all Text elements is a review aid, not a validation result.
    module OpenCaptions
      # Fewer bracketed Text elements do not suggest a caption track.
      MINIMUM = 3
      # Nor does a share of all Text elements at or below this.
      MINIMUM_SHARE = Rational(4, 100)
      SAMPLES = { '25%' => Rational(1, 4), '50%' => Rational(1, 2), '75%' => Rational(3, 4) }.freeze
      EXCERPT = 60
      module_function

      # tracks: inspected MainSubtitle references in reel order, each
      # { reel:, origin:, edit_rate:, entry_point:, duration:, summary: }.
      # origin is the reel's composition position in seconds, nil if unknown.
      def finding(tracks, edit_rate)
        texts = tracks.sum { |track| track[:summary][:text_count].to_i }
        bracketed = tracks.flat_map do |track|
          Array(track[:summary][:bracketed_texts]).map { |text| locate(track, text) }
        end
        return nil if bracketed.size < MINIMUM || bracketed.size <= texts * MINIMUM_SHARE
        # Composition order; an invalid TimeIn sorts last within its reel.
        bracketed = bracketed.each_with_index.sort_by { |entry, index| [entry[:reel], entry[:offset] || Float::INFINITY, index] }.map(&:first)
        samples = SAMPLES.map do |label, quantile|
          { position: label }.merge(bracketed[(bracketed.size * quantile).floor].slice(:reel, :text, :reel_seconds, :seconds))
        end
        percent = format('%.1f', 100.0 * bracketed.size / texts)
        { message: "MainSubtitle is probably used as open captions: #{bracketed.size} of #{texts} Text elements (#{percent}%) " \
          'are enclosed in [], () or //. Review samples in composition order: ' +
            samples.map { |sample| describe(sample, edit_rate) }.join('; '),
          bracketed: bracketed.size, texts: texts, samples: samples }
      end

      def locate(track, text)
        rate = track[:edit_rate]
        entry, duration = Timing.units(track[:entry_point]), Timing.units(track[:duration])
        offset = text[:seconds] && Rational(text[:seconds])
        if offset && rate && rate.positive? && entry && duration
          # TimeIn is on the asset's native timeline; EntryPoint maps it to the reel.
          position = offset - entry / rate.to_r
          position = nil unless position >= 0 && position < duration / rate.to_r
        end
        { reel: track[:reel], text: text[:text], offset: offset, reel_seconds: position&.to_s,
          seconds: (position && track[:origin] && track[:origin] + position)&.to_s }
      end

      def describe(sample, edit_rate)
        where = if sample[:reel_seconds]
          "at #{timecode(sample[:reel_seconds], edit_rate)}, " +
            (sample[:seconds] ? "composition position #{timecode(sample[:seconds], edit_rate)}" : 'composition timeline unavailable')
        else
          'outside playback window or timeline unavailable'
        end
        "#{sample[:position]}: reel #{sample[:reel]} #{where}: #{excerpt(sample[:text]).inspect}"
      end

      # Interop ticks seldom land on a frame boundary: name the frame containing TimeIn.
      def timecode(seconds, edit_rate)
        seconds = Rational(seconds)
        if edit_rate && edit_rate.positive? && edit_rate.denominator == 1
          seconds = Rational((seconds * edit_rate).floor, edit_rate)
        end
        Timing.format_position(seconds, edit_rate)
      end

      def excerpt(text)
        text.size > EXCERPT ? "#{text[0, EXCERPT - 16]}…#{text[-15, 15]}" : text
      end
    end
  end
end
