require "minitest/autorun"
require "active_support"
require_relative "../../lib/server/add_event_service"
require_relative "../../lib/server/event_validation_error"
require_relative "../fixtures/memory_sheets"

class AddEventServiceTest < Minitest::Test
  def setup
    @sheets = MemorySheets.new
    @service = AddEventService.new(google_sheets: @sheets, spreadsheet_id: "test-sheet", events_range: "Events!A:S")
    @event = {
      name: "Concerto de teste",
      start_date: "9/10/2026",
      start_time: "18:00",
      end_date: "09/10/2026",
      end_time: "20:00",
      location: "Largo do Pelourinho",
      description: "Concerto de teste com entrada gratuita.",
      category: "Música",
      organizer: "Organização de teste"
    }
  end

  def test_valid_dates_are_appended_without_changing_their_format
    %w[9/1/2026 09/1/2026 9/01/2026 09/01/2026].each do |date|
      setup
      capture_io do
        @service.add_event(@event.merge(start_date: date, end_date: date), submitter_email: "test@example.com")
      end

      assert_equal [date, date], @sheets.rows.last.values_at(3, 5)
    end
  end

  def save(event = @event, **options)
    result = nil
    capture_io { result = @service.add_event(event, submitter_email: "test@example.com", **options) }
    result
  end

  def test_phone_is_sent_as_text_without_changing_dates_or_times
    @sheets.headers.reverse!
    assert_equal "added", save(@event.merge(contact_tel: "+351 291 123 456"))[:status]

    columns = @sheets.headers.zip(@sheets.rows.fetch(0)).to_h
    assert_equal "'+351 291 123 456", columns.fetch("phone")
    assert_equal ["9/10/2026", "18:00", "09/10/2026", "20:00"],
      columns.values_at("start_date", "start_time", "end_date", "end_time")
  end

  def test_missing_phone_is_sent_as_empty
    assert_equal "added", save[:status]

    assert_equal "", @sheets.rows.fetch(0).fetch(@sheets.headers.index("phone"))
  end

  def test_equivalent_replay_ignores_metadata_and_normalizes_dates_case_and_whitespace
    original = save(image_path: "original.webp")
    replay = save(@event.merge(name: "  CONCERTO   DE TESTE ", start_date: "09/10/2026"), image_path: "new-uuid.webp")

    assert_equal "added", original[:status]
    assert_equal "skipped", replay[:status]
    assert_equal "Events!A2:S2", replay[:existing_row]
    assert_equal 1, @sheets.rows.size
  end

  def test_material_differences_are_conflicts_with_existing_data
    save
    result = save(@event.merge(start_time: "19:00", location: "Biblioteca Municipal"))

    assert_equal "conflict", result[:status]
    assert_equal "19:00", result[:event][:start_time]
    candidate = result[:candidates].first
    assert_equal "Events!A2:S2", candidate[:reference]
    assert_includes candidate[:differences], :start_time
    assert_includes candidate[:differences], :location
    assert_equal "18:00", candidate[:event][:start_time]
    assert_equal 1, @sheets.rows.size
  end

  def test_omitted_contacts_and_links_are_already_covered_without_publishing_an_image
    saved = @event.merge(contact_email: "info@example.com", contact_tel: "+351 291 123 456",
      event_link1: "https://example.com/Agenda", event_link2: "https://example.com/Tickets",
      event_link3: "https://example.com/Details", event_link4: "https://example.com/Booking")
    save(saved)
    result = nil
    capture_io do
      result = @service.add_event(@event, submitter_email: "test@example.com") { flunk "A covered replay must not publish an image" }
    end

    assert_equal "skipped", result[:status]
    assert_equal "Events!A2:S2", result[:existing_row]
    assert_equal 1, @sheets.rows.size
  end

  def test_new_contacts_and_links_remain_visible_as_conflicts
    save
    incoming = @event.merge(contact_email: "info@example.com", contact_tel: "+351 291 123 456", event_link1: "https://example.com/Agenda")
    result = save(incoming)

    assert_equal "conflict", result[:status]
    assert_equal %i[contact_email contact_tel event_link1], result[:candidates].first[:differences]
    assert_equal incoming, result[:event]
    assert_equal 1, @sheets.rows.size
  end

  def test_missing_times_do_not_choose_between_same_name_sessions
    save
    later = @event.merge(start_time: "21:00", end_time: "22:00")
    conflict = save(later)
    save(later, distinct_from: conflict[:candidates].map { |candidate| candidate[:fingerprint] })

    incoming = @event.merge(start_time: "", end_time: "")
    result = save(incoming)

    assert_equal "conflict", result[:status]
    first, second = result[:candidates]
    assert_equal ["Events!A2:S2", "Events!A3:S3"], result[:candidates].map { |candidate| candidate[:reference] }

    pending = save(incoming, distinct_from: [first[:fingerprint]])

    assert_equal "conflict", pending[:status]
    assert_equal [second], pending[:candidates]
    assert_equal 2, @sheets.rows.size
  end

  def test_ordinal_spelling_in_name_does_not_create_another_occurrence
    save(@event.merge(name: "22.º Torneio de golfe"))
    result = save(@event.merge(name: "22º Torneio de golfe"))

    assert_equal "skipped", result[:status]
    assert_equal "conflict", save(@event.merge(name: "23º Torneio de golfe"))[:status]
    assert_equal 1, @sheets.rows.size
  end

  def test_embedded_url_paths_in_descriptions_keep_their_case
    save(@event.merge(description: "Consulte o programa em https://example.com/Agenda."))
    result = save(@event.merge(description: "Consulte o programa em https://example.com/agenda."))

    assert_equal "conflict", result[:status]
    assert_includes result[:candidates].first[:differences], :description
    assert_equal "skipped", save(@event.merge(description: "CONSULTE O PROGRAMA EM https://example.com/Agenda."))[:status]
    assert_equal 1, @sheets.rows.size
  end

  def test_description_changes_cannot_be_hidden_by_other_matching_fields
    save
    ["Evento cancelado.", "Sessão adicional às 21:00.", "Entrada: 20 €.", "Inscrições até 12/10/2026."].each do |change|
      result = save(@event.merge(description: "#{@event[:description]} #{change}"))

      assert_equal "conflict", result[:status], change
      assert_includes result[:candidates].first[:differences], :description
    end
    assert_equal 1, @sheets.rows.size
  end

  def test_changed_name_category_and_venue_still_produce_review_candidates_on_same_day
    save
    result = save(@event.merge(name: "Apresentação de música", category: "Arte", location: "Outro local"))

    assert_equal "conflict", result[:status]
    assert_equal 1, @sheets.rows.size
  end

  def test_documentary_with_reworded_title_and_venue_still_reaches_review
    documentary = @event.merge(name: "História Florestal do Porto Santo", start_date: "21/11/2026", end_date: "",
      end_time: "", location: "Centro Cultural e de Congressos", description: "Documentário de Francisco Manso no Centro Cultural.",
      category: "Comunidade & Cultura", organizer: "Reserva da Biosfera da Ilha do Porto Santo")
    save(documentary)

    result = save(documentary.except(:organizer).merge(name: "Apresentação do documentário História Florestal do Porto Santo",
      location: "Auditório do CCC", description: "Apresentação do documentário produzido por Francisco Manso, às 18:00.", category: "Arte"))

    assert_equal "conflict", result[:status]
    assert_equal "Events!A2:S2", result[:candidates].first[:reference]
    assert_equal 1, @sheets.rows.size
  end

  def test_programme_and_single_occurrence_with_missing_organizer_still_reach_review
    arraial = @event.merge(name: "Arraial do Santíssimo Sacramento", start_date: "5/9/2026", end_date: "", start_time: "18:45",
      end_time: "", location: "Salão Paroquial / Igreja de Nossa Senhora da Piedade", description: "Arruada, missa vespertina e folclore.",
      category: "Comunidade & Cultura", organizer: "Confraria do Santíssimo Sacramento")
    save(arraial)

    result = save(arraial.except(:organizer).merge(name: "Festa do Santíssimo Sacramento", start_time: "18:00", end_date: "6/9/2026",
      location: "Igreja de Nossa Senhora da Piedade", description: "Festa religiosa nos dias 5 e 6, a partir das 18:00."))

    assert_equal "conflict", result[:status]
    assert_equal "Events!A2:S2", result[:candidates].first[:reference]
    assert_equal 1, @sheets.rows.size
  end

  def test_opening_concert_in_vila_baleira_reaches_review_against_the_festival
    festival = {name: "Festival Colombo 2026", start_date: "17/9/2026", end_date: "20/9/2026",
                location: "Vila Baleira, Porto Santo", category: "Comunidade & Cultura", description: "Festival histórico com concertos."}
    save(festival)
    result = save(festival.merge(name: "Festival Colombo 2026 — Concerto de Abertura", end_date: "", start_time: "21:30",
      location: "Largo das Palmeiras", category: "Música", description: "Concerto de abertura."))

    assert_equal "conflict", result[:status]
    assert_equal ["Events!A2:S2"], result[:candidates].map { |candidate| candidate[:reference] }
    assert_equal 1, @sheets.rows.size
  end

  def test_citywide_festival_does_not_match_an_unrelated_hotel_event_the_next_day
    save(@event.merge(name: "Festival Colombo 2026", start_date: "17/9/2026", end_date: "20/9/2026",
      location: "Vila Baleira, Porto Santo"))
    lunch = save(@event.merge(name: "Almoço no hotel", start_date: "18/9/2026", end_date: "", location: "Hotel Vila Baleira"))

    assert_equal "added", lunch[:status]
    assert_equal 2, @sheets.rows.size
  end

  def test_second_day_at_a_known_alias_reaches_review
    festival = {name: "Festival Gastronómico do Porto Santo", start_date: "3/12/2026", end_date: "6/12/2026",
                location: "The Navigator Columbus", category: "Comida", description: "Show cooking ao vivo."}
    save(festival)
    result = save(festival.merge(name: "Show Cooking Dia 2", start_date: "4/12/2026", end_date: "",
      location: "Hotel The Navigator Colombus"))

    assert_equal "conflict", result[:status]
    assert_equal ["Events!A2:S2"], result[:candidates].map { |candidate| candidate[:reference] }
    assert_equal 1, @sheets.rows.size
  end

  def test_independent_exhibitions_with_crossing_dates_can_share_a_venue
    crossing_exhibitions.permutation.each do |stored, incoming|
      setup
      @sheets.approved_rows << @sheets.headers.map { |header| stored[EventDuplicateCheck::FIELD_COLUMNS.key(header)].to_s }

      assert_equal "added", save(incoming)[:status]
      assert_equal [incoming[:name]], @sheets.rows.map { |row| row.fetch(@sheets.headers.index("name")) }
    end
  end

  def test_containment_and_possible_corrections_at_the_same_venue_still_reach_review
    exhibition, nativity = crossing_exhibitions
    save(exhibition)
    [
      nativity.merge(end_date: "30/12/2026"),
      nativity.merge(start_date: "31/12/2026"),
      nativity.except(:organizer),
      nativity.merge(organizer: "Desconhecido"),
      nativity.merge(organizer: "Direção Regional dos Arquivos"),
      nativity.merge(name: "Mostra de imagens e memória do Porto Santo"),
      nativity.merge(description: "Novas datas para a #{exhibition[:name]}.")
    ].each do |incoming|
      result = save(incoming)

      assert_equal "conflict", result[:status], incoming.inspect
      assert_equal ["Events!A2:S2"], result[:candidates].map { |candidate| candidate[:reference] }
    end
    assert_equal 1, @sheets.rows.size
  end

  def test_short_or_generic_titles_still_reach_review_for_crossing_events
    exhibition, nativity = crossing_exhibitions
    [
      ["Exposição de Luz", "Exposição Luz"],
      ["Festival Luz", "Ciclo Luz"],
      ["Exposição", "Mostra de pintura"]
    ].each do |stored_title, incoming_title|
      setup
      first = save(exhibition.merge(name: stored_title, description: "Trabalhos de artistas locais."))
      result = save(nativity.merge(name: incoming_title, description: "Trabalhos em barro e madeira."))

      assert_equal "conflict", result[:status], "#{stored_title} / #{incoming_title}"
      assert_equal [first[:range]], result[:candidates].map { |candidate| candidate[:reference] }
      assert_equal 1, @sheets.rows.size
    end
  end

  def test_same_day_exhibitions_keep_the_shared_title_word
    earlier = @event.merge(name: "Exposição Fotografia", start_time: "09:00", end_time: "10:00",
      location: "Biblioteca Municipal", category: "Arte", organizer: "Município", description: "Mostra de fotografias.")
    later = earlier.merge(name: "Exposição Bordados", start_time: "10:00", end_time: "11:00",
      category: "Comunidade & Cultura", organizer: "Cooperativa Horizonte", description: "Trabalhos em tecido.")

    first = save(earlier)
    result = save(later)

    assert_equal "conflict", result[:status]
    assert_equal [first[:range]], result[:candidates].map { |candidate| candidate[:reference] }
    assert_equal 1, @sheets.rows.size
  end

  def test_crossing_exhibitions_still_reach_review_with_weak_organizer_or_reused_description
    exhibition, nativity = crossing_exhibitions
    prose = "Trabalhos de artistas locais, com visitas guiadas."
    results = [
      [exhibition, nativity.merge(organizer: "N/D")],
      [exhibition.merge(organizer: "Câmara Municipal do Porto Santo"), nativity],
      [exhibition.merge(description: prose), nativity.merge(description: "Novas datas — Trabalhos de artistas locais com visitas guiadas!")]
    ].map do |stored, incoming|
      setup
      save(stored)
      save(incoming)
    end

    assert_equal %w[conflict conflict conflict], results.map { |result| result[:status] }
    results.each { |result| assert_equal ["Events!A2:S2"], result[:candidates].map { |candidate| candidate[:reference] } }
    assert_equal 1, @sheets.rows.size
  end

  def test_crossing_description_comparison_preserves_distinct_url_paths
    exhibition, nativity = crossing_exhibitions
    save(exhibition.merge(description: "Consulte https://example.org/Agenda"))

    result = save(nativity.merge(description: "Novas datas. Consulte https://EXAMPLE.org/agenda"))

    assert_equal "added", result[:status]
    assert_equal 2, @sheets.rows.size
  end

  def crossing_exhibitions
    [
      {
        name: "Exposição Imagens e Memória do Concelho do Porto Santo",
        start_date: "1/10/2026", end_date: "31/12/2026",
        location: "Hall de entrada da Câmara Municipal do Porto Santo",
        description: "Exposição Imagens e Memória do Concelho do Porto Santo, a decorrer até 31 de dezembro de 2026, no hall de entrada da Câmara Municipal do Porto Santo.",
        category: "Arte", organizer: "Direção Regional dos Arquivos, das Bibliotecas e do Livro", price_type: "Gratuito"
      },
      {
        name: "Exposição «Presépios da Nossa Reserva da Biosfera»",
        start_date: "14/12/2026", end_date: "15/1/2027", location: "Hall de entrada da Câmara Municipal",
        description: "Exposição dos trabalhos do concurso. A abertura e a entrega dos prémios estão previstas para 14 de dezembro.",
        category: "Arte", organizer: "Município do Porto Santo", price_type: "Desconhecido",
        contact_email: "reservabiosfera@cm-portosanto.pt", event_link1: "https://www.cm-portosanto.pt"
      }
    ]
  end

  def test_distinct_venues_and_titles_still_reach_review_with_shared_evidence
    club = {name: "Clube de leitura", start_date: "03/12/2026", location: "Biblioteca Municipal",
            category: "Aprendizagem & Workshops", description: "Leitura e conversa."}
    tournament = {name: "Torneio Vila Baleira", start_date: "03/12/2026", location: "Porto Santo Golf",
                  category: "Desporto", description: "Torneio de golfe."}
    link = "https://example.org/programa"
    [
      [club.merge(event_link1: link), tournament.merge(event_link2: "https://EXAMPLE.org/programa")],
      [club.merge(description: "Leitura e conversa, seguida de debate."), tournament.merge(description: "Leitura e conversa — seguida de debate.")],
      [club.merge(organizer: "Câmara Municipal (Porto Santo)"), tournament.merge(organizer: "Camara Municipal — Porto Santo")],
      [club.merge(contact_tel: "+351 291 985 289"), tournament.merge(contact_tel: "291-985-289")],
      [club.merge(description: "Inclui o Torneio Vila Baleira no dia 3."), tournament],
      [club.merge(category: "Musica"), tournament.merge(category: "Música")],
      [club.merge(name: "DJ 7"), tournament.merge(name: "DJ 7")],
      [club, tournament]
    ].each do |stored, incoming|
      @sheets.approved_rows.replace([@sheets.headers.map { |header| stored[EventDuplicateCheck::FIELD_COLUMNS.key(header)].to_s }])
      @service = AddEventService.new(google_sheets: @sheets, spreadsheet_id: "test-sheet", events_range: "Events!A:S")
      result = save(incoming)
      if stored == club && incoming == tournament
        assert_equal "added", result[:status]
      else
        assert_equal "conflict", result[:status], stored.inspect
        assert_equal ["Approved!A2:S2"], result[:candidates].map { |candidate| candidate[:reference] }
        assert_empty @sheets.rows
      end
    end
  end

  def test_different_url_paths_do_not_link_otherwise_distinct_events
    club = @event.merge(name: "Clube de leitura", location: "Biblioteca Municipal", start_time: "", end_time: "",
      organizer: "", description: "Programa em https://example.org/Agenda", event_link1: "https://example.org/Agenda")
    save(club)
    result = save(club.merge(name: "Torneio de golfe", location: "Porto Santo Golf", category: "Desporto",
      description: "Programa em https://example.org/agenda", event_link1: "https://example.org/agenda"))

    assert_equal "added", result[:status]
    assert_equal 2, @sheets.rows.size
  end

  def test_other_dates_remain_separate_and_in_request_replays_are_skipped
    results = [@event, @event.merge(start_date: "10/10/2026", end_date: "10/10/2026"), @event].map { |event| save(event) }

    assert_equal %w[added added skipped], results.map { |result| result[:status] }
    assert_equal 2, @sheets.rows.size
    assert_equal 1, @sheets.reads.count("Approved!A:S")
  end

  def test_camara_batch_saves_both_december_12_events_in_either_order
    run, concert = camara_december_events
    concert = concert.except(:organizer).merge(price_type: "Desconhecido")
    run = run.merge(price_type: "Desconhecido")
    [run, concert].permutation.each do |batch|
      setup
      results = save_batch(batch)

      assert_equal %w[added added], results.map { |result| result[:status] }, batch.map { |event| event[:name] }.join(", ")
      assert_equal batch.map { |event| event[:name] }, @sheets.rows.map { |row| row.fetch(@sheets.headers.index("name")) }
      assert_equal results.map { |result| ["skipped", result.fetch(:range)] },
        save_batch(batch).map { |result| result.values_at(:status, :existing_row) }
      assert_equal 2, @sheets.rows.size
    end
  end

  def test_camara_ocr_saves_the_concert_without_an_organizer_and_skips_a_repeat
    run, concert = camara_december_events
    run = run.merge(price_type: "Desconhecido")
    @sheets.approved_rows << @sheets.headers.map { |header| run[EventDuplicateCheck::FIELD_COLUMNS.key(header)].to_s }
    concert = concert.except(:organizer).merge(price_type: "Desconhecido", responsibility_agreement: "on")

    added = save_batch([concert]).first
    assert_equal "added", added[:status]
    assert_equal({status: "skipped", existing_row: added[:range], index: 0}, save_batch([concert]).first)
    assert_equal 1, @sheets.rows.size
  end

  def test_shared_phone_in_an_existing_row_with_an_apostrophe_still_requires_review
    run, concert = camara_december_events
    phone = "+351 291 985 289"
    ["'#{phone}", "#{phone}'"].each do |stored_phone|
      setup
      stored = run.merge(contact_tel: stored_phone)
      @sheets.approved_rows << @sheets.headers.map { |header| stored[EventDuplicateCheck::FIELD_COLUMNS.key(header)].to_s }
      result = save(concert.except(:organizer).merge(contact_tel: "291-985-289"))

      assert_equal "conflict", result[:status], stored_phone
      assert_equal [["Approved!A2:S2", run[:name]]],
        result[:candidates].map { |candidate| [candidate[:reference], candidate[:event][:name]] }
      assert_empty @sheets.rows
    end
  end

  def test_a_known_organizer_can_be_an_acronym
    run, concert = camara_december_events

    results = save_batch([run.merge(organizer: "FPN / ANM"), concert.except(:organizer)])

    assert_equal %w[added added], results.map { |result| result[:status] }
  end

  def test_programme_and_concert_at_distinct_venues_conflict_with_shared_details
    _, concert = camara_december_events
    link = "https://example.org/programa/natal"
    programme = {
      name: "Programa cultural", start_date: concert[:start_date], start_time: "19:00", end_time: "22:00",
      location: "Biblioteca Municipal", category: "Comunidade & Cultura",
      description: "Atividades no adro."
    }
    concert = concert.merge(location: "Auditório da Câmara Municipal")

    {
      shared_link: [programme.merge(description: "Atividades no adro. Consulte (#{link})."), concert.merge(event_link1: link)],
      quoted_link: [programme.merge(description: "Atividades no adro. Consulte «#{link}»."), concert.merge(event_link1: link)],
      reused_description: [programme.merge(description: "Atividades no adro. #{concert[:description]}"), concert]
    }.each do |scenario, pair|
      pair.permutation.each do |batch|
        setup
        first, second = save_batch(batch)

        assert_equal %w[added conflict], [first[:status], second[:status]], scenario
        assert_equal [[first[:range], batch.first[:name]]],
          second[:candidates].map { |candidate| [candidate[:reference], candidate[:event][:name]] }
        assert_equal 1, @sheets.rows.size
      end
    end
  end

  def test_crossing_events_reach_review_with_a_shared_link
    exhibition, nativity = crossing_exhibitions
    link = "https://example.org/programa/natal"
    exhibition = exhibition.merge(description: "Mais informações (#{link}).")
    nativity = nativity.merge(event_link1: link)

    [exhibition, nativity].permutation.each do |batch|
      setup
      first, second = save_batch(batch)

      assert_equal %w[added conflict], [first[:status], second[:status]]
      assert_equal [[first[:range], batch.first[:name]]],
        second[:candidates].map { |candidate| [candidate[:reference], candidate[:event][:name]] }
      assert_equal 1, @sheets.rows.size
    end
  end

  def test_camara_concert_time_and_contos_description_changes_still_reach_review
    run, concert = camara_december_events
    concert = concert.except(:organizer)
    contos = {name: "Contos de Natal", start_date: "9/12/2026", start_time: "18:00",
              location: "Biblioteca Municipal do Porto Santo", category: "Comunidade & Cultura", price_type: "Desconhecido",
              organizer: "Câmara Municipal do Porto Santo",
              description: "Sessão de leitura e partilha de valores e histórias de Natal para adultos e crianças."}
    @sheets.approved_rows.concat([run, concert, contos].map do |event|
      @sheets.headers.map { |header| event[EventDuplicateCheck::FIELD_COLUMNS.key(header)].to_s }
    end)

    revised_contos = contos.except(:organizer).merge(start_date: "09/12/2026", description: "Sessão de leitura de contos de Natal.")
    results = save_batch([concert.merge(start_time: "21:00"), revised_contos])

    assert_equal %w[conflict conflict], results.map { |result| result[:status] }
    assert_equal [[["Approved!A3:S3", "Concerto de Natal"]], [["Approved!A4:S4", "Contos de Natal"]]],
      results.map { |result| result[:candidates].map { |candidate| [candidate[:reference], candidate[:event][:name]] } }
    assert_empty @sheets.rows
  end

  def test_single_day_exception_requires_distinct_evidence
    run, concert = camara_december_events
    link = "https://example.org/programa"
    {
      missing_time: [run.except(:start_time), concert],
      same_time: [run, concert.merge(start_time: run[:start_time])],
      missing_both_organizers: [run.except(:organizer), concert.except(:organizer)],
      placeholder_organizer: [run.merge(organizer: "Organização por confirmar"), concert.except(:organizer)],
      placeholder_organizer_label: [run.merge(organizer: "Organizador a anunciar"), concert.except(:organizer)],
      undisclosed_organizer: [run.merge(organizer: "Não divulgado"), concert.except(:organizer)],
      expressly_no_organizer: [run.merge(organizer: "Sem organizador"), concert.except(:organizer)],
      empty_organizer_label: [run.merge(organizer: "Organização"), concert.except(:organizer)],
      numeric_organizer: [run.merge(organizer: "00"), concert.except(:organizer)],
      missing_organizer_marker: [run.merge(organizer: "N/D"), concert.except(:organizer)],
      island_as_organizer: [run.merge(organizer: "Ilha do Porto Santo"), concert.except(:organizer)],
      same_category: [run, concert.merge(category: run[:category])],
      related_organizer: [run, concert.merge(organizer: "BRGYM Porto Santo")],
      alternate_title: [concert.merge(name: "Natal em Concerto", description: "Espetáculo com três grupos corais."),
        concert.merge(start_time: "21:00", category: "Comunidade & Cultura", organizer: "Casa do Povo de São Martinho")],
      programme: [run.merge(name: "Programa cultural", description: "Atividades durante todo o dia. Às 20:00, Concerto de Natal."),
        concert.except(:organizer)],
      timed_programme: [run.merge(name: "Programa cultural", start_time: "19:00", end_time: "22:00", location: concert[:location],
        description: "Atividades no adro e atuação dos grupos corais às 20h.", category: "Comunidade & Cultura"), concert.except(:organizer)],
      reused_description: [run.merge(description: "Nova hora. #{concert[:description]}"), concert],
      shared_contact: [run.merge(contact_tel: "+351 291 985 289"), concert.merge(contact_tel: "291-985-289")],
      shared_link: [run.merge(event_link1: link), concert.except(:organizer).merge(event_link2: link)],
      link_in_description: [run.merge(description: "Inscrições (#{link})."), concert.merge(event_link1: link)],
      multiday: [run, concert.merge(end_date: "13/12/2026")]
    }.each do |scenario, batch|
      setup

      first, second = save_batch(batch)

      assert_equal %w[added conflict], [first[:status], second[:status]], scenario
      assert_equal [first[:range]], second[:candidates].map { |candidate| candidate[:reference] }, scenario
      assert_equal 1, @sheets.rows.size, scenario
    end
  end

  def save_batch(events)
    service = AddEventService.new(google_sheets: @sheets, spreadsheet_id: "test-sheet", events_range: "Events!A:S")
    results = nil
    capture_io { results = service.add_events(events, submitter_email: "test@example.com", image_path: "camara.webp") }
    results
  end

  def camara_december_events
    [
      {name: "Move & Brunch", start_date: "12/12/2026", start_time: "09:30",
       description: "Corrida de 5 km acompanhada por DJ, com opção de pilates e brunch após o desporto. Inscrição necessária.",
       category: "Desporto", organizer: "BRGYM"},
      {name: "Concerto de Natal", start_date: "12/12/2026", start_time: "20:00", location: "Igreja Matriz",
       description: "Atuação do Coro Infantojuvenil, do Coro do Centro Comunitário e do Grupo Coral da Casa do Povo de São Martinho.",
       category: "Música", organizer: "Junta de Freguesia do Porto Santo"}
    ]
  end

  def test_overlapping_events_without_venues_do_not_share_a_known_place
    first = @event.except(:location).merge(start_date: "01/11/2026", end_date: "03/11/2026")
    second = first.merge(name: "Outro evento", start_date: "02/11/2026")

    assert_equal "added", save(first)[:status]
    assert_equal "added", save(second)[:status]
  end

  def test_approved_is_checked_even_when_target_is_another_tab
    save
    @sheets.approved_rows << @sheets.rows.pop
    @service = AddEventService.new(google_sheets: @sheets, spreadsheet_id: "test-sheet", events_range: "Events!A:O")

    result = save

    assert_equal "skipped", result[:status]
    assert_equal "Approved!A2:S2", result[:existing_row]
    assert_empty @sheets.rows
  end

  def test_reordered_headers_are_used_for_reading_and_appending
    @sheets.headers.reverse!
    save

    assert_equal @event[:name], @sheets.rows.first[@sheets.headers.index("name")]
    assert_equal "skipped", save[:status]
  end

  def test_live_read_failure_never_appends
    @sheets.read_error = "Sheets unavailable"

    capture_io { assert_raises(StandardError) { @service.add_event(@event, submitter_email: "test@example.com") } }

    assert_empty @sheets.rows
  end

  def test_missing_headers_fail_closed
    @sheets.headers.delete("name")

    capture_io { assert_raises(StandardError) { @service.add_event(@event, submitter_email: "test@example.com") } }

    assert_empty @sheets.rows
  end

  def test_distinct_occurrence_requires_acknowledging_the_actual_candidate
    save
    incoming = @event.merge(start_time: "19:00")
    conflict = save(incoming)
    result = save(incoming, distinct_from: conflict[:candidates].map { |candidate| candidate[:fingerprint] })

    assert_equal "added", result[:status]
    assert_equal 2, @sheets.rows.size
    assert_equal "skipped", save(incoming)[:status]
  end

  def test_acknowledgement_is_invalid_when_input_changes
    save
    conflict = save(@event.merge(start_time: "19:00"))
    result = save(@event.merge(location: "Outro local"), distinct_from: conflict[:candidates].map { |candidate| candidate[:fingerprint] })

    assert_equal "conflict", result[:status]
    assert_equal ["Events!A2:S2"], result[:candidates].map { |candidate| candidate[:reference] }
    assert_equal 1, @sheets.rows.size
  end

  def test_tournament_already_in_aggregate_description_reaches_review
    aggregate = @event.merge(name: "Porto Santo Golfe", start_date: "1/11/2026", end_date: "29/11/2026", location: "Porto Santo Golfe", description: "14 - Torneio Vila Baleira.", category: "Desporto")
    save(aggregate)
    tournament = aggregate.merge(name: "Torneio Vila Baleira", start_date: "14/11/2026", end_date: "14/11/2026")
    result = save(tournament)

    assert_equal "conflict", result[:status]
    assert_equal aggregate[:description], result[:candidates].first[:event][:description]
    assert_equal 1, @sheets.rows.size
  end

  def test_lost_append_response_is_reconciled_from_live_data_before_retry
    real_append = @sheets.method(:append_row)
    @sheets.define_singleton_method(:append_row) do |*arguments|
      real_append.call(*arguments)
      raise "Response lost"
    end
    capture_io { assert_raises(RuntimeError) { @service.add_event(@event, submitter_email: "test@example.com") } }

    assert_equal "skipped", save[:status]
    assert_equal 1, @sheets.rows.size
  end

  def test_duplicate_does_not_publish_another_image
    save
    published = false
    capture_io { @service.add_event(@event, submitter_email: "test@example.com") { published = true } }

    refute published
  end

  def test_named_range_with_shifted_header_preserves_real_row_reference
    save
    stored_row = @sheets.rows.pop
    requested = []
    read = @sheets.method(:get_values)
    @sheets.define_singleton_method(:get_values) do |id, range|
      requested << range
      if range == "Approved!A:S"
        read.call(id, range)
      else
        MemorySheets::Response.new("'Events ! 2026'!B10:T11", [headers, stored_row])
      end
    end
    @service = AddEventService.new(google_sheets: @sheets, spreadsheet_id: "test-sheet", events_range: "EventTable")

    result = save

    assert_equal "skipped", result[:status]
    assert_equal "'Events ! 2026'!B11:T11", result[:existing_row]
    assert_includes requested, "'Events ! 2026'!B10:T"
  end

  def test_invalid_dates_never_reach_the_sheet
    %i[start_date end_date].each do |field|
      ["09/10/26", "09/10/2026junk", "09/10/2026\njunk", "31/02/2026"].each do |date|
        error = nil
        capture_io do
          error = assert_raises(EventValidationError) do
            @service.add_event(@event.merge(field => date), submitter_email: "test@example.com")
          end
        end

        assert error.validation_errors.key?(field), "Expected #{field} error for #{date.inspect}"
        assert_empty @sheets.rows
      end
    end
  end

  def test_same_day_time_order_is_checked_across_different_date_padding
    capture_io do
      error = assert_raises(EventValidationError) do
        @service.add_event(@event.merge(end_time: "17:00"), submitter_email: "test@example.com")
      end
      assert error.validation_errors.key?(:end_time)
    end

    assert_empty @sheets.rows
  end

  def test_other_event_validation_errors_also_prevent_an_append
    capture_io do
      error = assert_raises(EventValidationError) do
        @service.add_event(@event.merge(category: "Unknown"), submitter_email: "test@example.com")
      end
      assert error.validation_errors.key?(:category)
    end

    assert_empty @sheets.rows
  end
end
