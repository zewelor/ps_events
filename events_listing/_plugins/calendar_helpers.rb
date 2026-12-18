# frozen_string_literal: true

module Jekyll
  module CalendarHelpers
    require "time"
    require "uri"
    require "icalendar"

    DEFAULT_CALENDAR_DURATION = 60 * 60

    def calendar_notice(event)
      return unless default_calendar_duration?(event)

      "A hora de fim não foi indicada. O calendário reserva 1 hora por defeito."
    end

    # Generate a Google Calendar URL for an event hash
    def google_calendar_url(event, timezone = "Europe/Lisbon")
      start_time = parse_time(event["start_date"], event["start_time"])
      end_time = event_end_time(event, start_time)

      # Handle full-day events (when both times are empty)
      is_full_day = is_full_day_event?(event)

      if is_full_day
        start_date = parse_date_only(event["start_date"])
        end_date = parse_date_only(event["end_date"]) || start_date
        return "" unless start_date

        # For full-day events, use date format YYYYMMDD
        dates_param = "#{format_google_date(start_date)}/#{format_google_date(end_date + 1)}"
      else
        return "" unless start_time && end_time

        dates_param = "#{format_google_time(start_time)}/#{format_google_time(end_time)}"
      end

      params = {
        action: "TEMPLATE",
        text: event["_name"].to_s.strip,
        dates: dates_param,
        details: calendar_description(event),
        location: event["location"].to_s.strip,
        ctz: timezone
      }
      "https://www.google.com/calendar/render?" + URI.encode_www_form(params)
    end

    # Generate an ICS string for an event hash
    def event_to_ics(event)
      start_time = parse_time(event["start_date"], event["start_time"])
      end_time = event_end_time(event, start_time)

      # Handle full-day events (when both times are empty)
      is_full_day = is_full_day_event?(event)

      cal = Icalendar::Calendar.new
      cal.append_custom_property("X-WR-CALNAME", "Evento PXO Pulse")
      ev = Icalendar::Event.new

      if is_full_day
        start_date = parse_date_only(event["start_date"])
        end_date = parse_date_only(event["end_date"]) || start_date
        if start_date
          ev.dtstart = Icalendar::Values::Date.new(start_date)
          ev.dtend = Icalendar::Values::Date.new(end_date + 1) if end_date
        end
      elsif start_time
        ev.dtstart = start_time
        ev.dtend = end_time if end_time
      end

      ev.summary = event["_name"].to_s.strip
      ev.location = event["location"].to_s.strip
      ev.description = calendar_description(event)
      cal.add_event(ev)
      cal.publish
      cal.to_ical
    end

    def event_ics_data_uri(event)
      encoded = URI.encode_www_form_component(event_to_ics(event)).gsub("+", "%20")
      "data:text/calendar;charset=utf-8,#{encoded}"
    end

    private

    def default_calendar_duration?(event)
      !event["start_time"].to_s.strip.empty? && event["end_time"].to_s.strip.empty?
    end

    def calendar_description(event)
      [event["description"].to_s.strip, calendar_notice(event)].compact.reject(&:empty?).join("\n\n")
    end

    def event_end_time(event, start_time)
      return start_time + DEFAULT_CALENDAR_DURATION if start_time && default_calendar_duration?(event)

      end_date = event["end_date"]
      end_date = event["start_date"] if end_date.nil? || end_date.to_s.strip.empty?
      parse_time(end_date, event["end_time"])
    end

    def is_full_day_event?(event)
      start_time = event["start_time"]
      end_time = event["end_time"]
      (start_time.nil? || start_time.to_s.strip.empty?) &&
        (end_time.nil? || end_time.to_s.strip.empty?)
    end

    def parse_date_only(date_str)
      return nil if date_str.nil? || date_str.to_s.strip.empty?

      Date.parse(date_str.to_s)
    rescue
      nil
    end

    def parse_time(date_str, time_str)
      return nil if date_str.nil? || date_str.to_s.strip.empty?
      return nil if time_str.nil? || time_str.to_s.strip.empty?

      str = date_str.to_s + " #{time_str}"
      # Parse time and treat as local Lisbon time (no timezone conversion)
      Time.parse(str)
    rescue
      nil
    end

    def format_google_time(t)
      # Format time in the original timezone instead of converting to UTC
      t.strftime("%Y%m%dT%H%M%S")
    end

    def format_google_date(d)
      d.strftime("%Y%m%d")
    end
  end
end

Liquid::Template.register_filter(Jekyll::CalendarHelpers)
