Read the meeting with Drive read_file_content on the Gemini doc, and Calendar get_event only if you
need more from the event. Use:
  - title  : the calendar event's summary (NOT the doc title, which has a date and "Notes by Gemini" added)
  - date   : the event's start date in {{TIMEZONE}}
  - source_id  : the Google Doc id
  - source_url : https://docs.google.com/document/d/<doc id>/edit
  - calendar_event_id : the Calendar event's id (for a recurring event, the id of THIS occurrence)
  - people : the names from the doc's "Invited" line (the text of each name link), except anyone
             whose calendar responseStatus is "declined". If a person has no name, use their email.
  - transcript : whether the doc has a "Transcript" tab with text in it (the organizer has to turn
             transcription on, so many meetings have none). Only note yes or no: never copy, type or
             print the transcript yourself. Another part of the sync copies it into the page exactly.
  - body   : ONLY the "Full notes" part of the doc, in this order and with these headings kept:
             Summary, Decisions, Next steps, Details. Leave out: the "Quick notes" tab, the invited
             list and attachments line, survey and feedback links, and the
             "You should review Gemini's notes" disclaimers. Do not add commentary. The transcript is NOT part of the
             body; it goes on its own page.
