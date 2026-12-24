# LIV: eventos de campanha por pessoa para o CRM (contrato F3, crm-contrato-f3.md).
# - 'aceito' de cada envio do executor do 5a;
# - 'saiu' (SALIR), 'respondeu', 'entregue' e 'lido' das mensagens de campanha: ver Crm::WhatsappEventosService.
# O status 'falha' assíncrono (failed depois do aceito) ainda não vai: a recusa no envio sai no resultado do lote.
# Os eventos vão para uma lista no Redis e o Crm::EventosFlushJob manda em lotes de até 500.
# DESLIGADO enquanto não houver CRM_EVENTOS_TOKEN no ambiente. Nada de telefone ou e-mail em log.
module Crm::Eventos
  LISTS = { id_crm: 'liv:crm_eventos:id_crm', contato: 'liv:crm_eventos:contato' }.freeze
  PATHS = { id_crm: '/api/campanhas/eventos', contato: '/api/campanhas/eventos-contato' }.freeze
  LOTE = 500

  # Pedido de saída (opt-out): a mensagem inteira tem de ser uma destas palavras (sem acento, caixa ou pontuação).
  # Cobre o botão de resposta rápida "SALIR" dos modelos em espanhol e o texto digitado.
  SAIR_PALAVRAS = %w[salir stop baja].freeze
  JANELA_RESPOSTA = 7.days

  # 'codigo' do evento 'falha' (o CRM exige; letras, números, _ . - até 40): o código de erro da Meta, ou estes.
  CODIGO_SEM_META = 'sem_retorno_meta'.freeze
  CODIGO_OPTOUT = 'optout_chat'.freeze
  # Com certeza não saiu daqui (conexão que nem abriu, erro no Chat antes da Meta): o CRM devolve ao reenvio.
  # Na dúvida nunca: 'sem_retorno_meta' (ou só 'rede: ...' no resultado do lote) tira a pessoa do reenvio.
  CODIGO_NAO_SAIU = 'nao_saiu'.freeze

  module_function

  def codigo_falha(codigo_meta)
    codigo = codigo_meta.to_s
    codigo.match?(/\A[A-Za-z0-9_.-]{1,40}\z/) ? codigo : CODIGO_SEM_META
  end

  def enabled?
    token.present?
  end

  # Token do executor que o CRM gera para o Chat Liv (diferente do token do Chat LHG); aceita os dois nomes.
  def token
    ENV['CRM_EVENTOS_TOKEN'].presence || ENV['CRM_EVENTOS_TOKEN_CHAT'].presence
  end

  def base_url
    ENV.fetch('CRM_EVENTOS_URL', 'https://crm.lhgmoteis.com.br')
  end

  # tipo: :id_crm (evento com "id_crm") ou :contato (evento com "telefone_e164").
  def push(tipo, evento)
    return unless enabled?

    tamanho = Redis::Alfred.with { |conn| conn.rpush(LISTS.fetch(tipo), evento.to_json) }
    # Só quando a fila completa um lote (500, 1000, …): acima de 500, cada push enfileirava um flush a mais (vazio).
    Crm::EventosFlushJob.perform_later if (tamanho % LOTE).zero?
  end

  def hora(time)
    time.in_time_zone('America/Guayaquil').iso8601
  end

  # "SALIR", "¡Salir!", "salir." ou o botão de resposta rápida "SALIR". "quiero salir hoy" não conta.
  # Com número junto não é saída: "Salir 12:00" é a hora de deixar a suíte.
  def saida?(texto)
    return false if texto.to_s.match?(/\p{N}/)

    SAIR_PALAVRAS.include?(I18n.transliterate(texto.to_s).downcase.gsub(/[^a-z ]/, ' ').squish)
  end

  # Mensagem do cliente no WhatsApp pedindo para sair: não vai para a IA (AgentBotListener).
  def mensagem_saida?(message)
    message.incoming? && message.inbox&.channel_type == 'Channel::Whatsapp' && saida?(message.content)
  end
end
