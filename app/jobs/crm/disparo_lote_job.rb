# LIV (5a): executa 1 lote de um disparo de WhatsApp do CRM, no worker de campanha.
# 1. GET do lote no CRM (Bearer do token de executor do Chat Liv):
#    - 409 pausado ou já enviado, 410 cancelado, 404: para;
#    - 425 fora da janela: reagenda para volta_em.
# 2. Envia pessoa a pessoa no ritmo da caixa (Whatsapp::CampaignThrottle). Quando o minuto enche, reagenda o
#    próprio job e, ao voltar, pede o MESMO lote de novo e pula quem já foi (retomada sem reenvio).
#    Cada envio vira contato + conversa + mensagem 'template' no Chatwoot, com additional_attributes.crm
#    (campanha, id_crm, ref 'disparo-<id>'), pronto para os status, o 'respondeu' e o 'saiu' (Crm::WhatsappEventosService),
#    e a IA vê a campanha no histórico. Quem tem a etiqueta optout-promocoes não recebe ('optout no chat').
#    Evento 'aceito' para cada envio. Evento 'falha' com 'codigo' só quando é certo que a pessoa não recebeu:
#    optout ('optout_chat'), recusa da Meta (o código dela), conexão que nem abriu ou erro no Chat antes da Meta
#    ('nao_saiu', que o CRM devolve ao reenvio). As demais recusas locais vão só no resultado do lote.
#    Antes de chamar a Meta a pessoa é marcada em 'tentados' (7 dias): quem foi marcado não recebe de novo.
#    Modelo com cabeçalho de imagem e lote sem whatsapp.cabecalho: todos voltam 'modelo pede imagem', sem Meta.
# 3. POST do resultado { enviados, ids_executor, falhas[{id_crm, motivo}] }, sem contato. Motivo 'rede: ...'
#    quer dizer "pode ter saído, a confirmar" (queda ou Meta sem resposta), SEM evento 'falha' (nunca 'nao_saiu' na
#    dúvida); o que com certeza não saiu daqui é 'conexao: ...' ou 'erro no chat: ...', com evento 'nao_saiu'.
# A trava do lote tem um dono (token): quem a perde para sem enviar e sem gravar o resultado.
# Nada de telefone ou nome em log.
class Crm::DisparoLoteJob < ApplicationJob
  queue_as :campaign

  class ResultadoNaoGravado < StandardError; end
  retry_on ResultadoNaoGravado, wait: :polynomially_longer, attempts: 10

  CHAVE = 'liv:crm_disparo:%<disparo>s:%<lote>d:%<tipo>s'.freeze
  TTL = 7.days
  OPTOUT = 'optout no chat'.freeze
  LOCK_TTL = 10.minutes
  INTERROMPIDO = 'rede: interrompido'.freeze
  SEM_RESPOSTA = 'rede: sem resposta da Meta'.freeze

  def perform(disparo_id, lote)
    @disparo_id = disparo_id.to_s
    @lote = lote.to_i
    return if Redis::Alfred.exists?(chave(:resultado))

    @token = SecureRandom.hex
    return unless Redis::Alfred.set(chave(:lock), @token, nx: true, ex: LOCK_TTL.to_i)

    begin
      executar
    ensure
      Redis::Alfred.delete_if_equals(chave(:lock), @token)
    end
  end

  private

  def chave(tipo)
    format(CHAVE, disparo: @disparo_id, lote: @lote, tipo: tipo)
  end

  # Renova só se a trava ainda for nossa; WATCH/MULTI aborta se ela mudar no meio.
  def renovar_trava
    minha = false
    Redis::Alfred.with do |c|
      c.watch(chave(:lock)) do
        next c.unwatch unless c.get(chave(:lock)) == @token

        minha = c.multi { |t| t.expire(chave(:lock), LOCK_TTL.to_i) }.present?
      end
    end
    minha
  end

  def executar
    response = HTTParty.get(Crm::Disparos.lote_url(@disparo_id, @lote), headers: Crm::Disparos.headers, timeout: 30)
    corpo = response.parsed_response.is_a?(Hash) ? response.parsed_response : {}
    case response.code
    when 200 then processar(corpo)
    when 425 then reagendar(Time.zone.parse(corpo['volta_em'].to_s) || 10.minutes.from_now)
    else
      motivos = corpo.slice('pausado', 'ja_enviado', 'cancelado').keys.join(',')
      Rails.logger.info "CRM disparo #{@disparo_id} lote #{@lote}: não enviado (HTTP #{response.code} #{motivos})"
    end
  end

  def reagendar(quando)
    self.class.set(wait_until: quando).perform_later(@disparo_id, @lote)
  end

  def processar(lote)
    inbox = Crm::Caixas.inbox(lote['marca'])
    return Rails.logger.error("CRM disparo #{@disparo_id} lote #{@lote}: marca sem caixa em CRM_CAIXA_POR_MARCA") unless inbox

    whatsapp = lote['whatsapp'].to_h
    sender = Crm::WhatsappTemplateSender.new(channel: inbox.channel, disparo_id: @disparo_id, whatsapp: whatsapp)
    sem_imagem = falta_imagem?(inbox, sender, whatsapp)

    pendentes(lote).each do |pessoa|
      break unless renovar_trava # perdeu a trava: nem envia, nem grava o resultado
      next falhou(pessoa['id_crm'], 'modelo pede imagem') if sem_imagem
      return reagendar(Whatsapp::CampaignThrottle.seconds_to_next_minute.seconds.from_now) unless Whatsapp::CampaignThrottle.take_slot!(inbox.id)

      enviar(inbox, sender, lote, pessoa)
    end
    gravar_resultado if renovar_trava
  end

  # Retomada: quem já foi enviado, já falhou ou já foi tentado neste lote não entra de novo.
  def pendentes(lote)
    Array(lote['pessoas']).reject { |pessoa| feito?(pessoa['id_crm']) }
  end

  # Modelo com cabeçalho de imagem e lote sem a imagem: a Meta recusaria todos; falha sem chamar a Meta.
  def falta_imagem?(inbox, sender, whatsapp)
    sender.imagem.blank? && componente(inbox, whatsapp, 'HEADER')&.dig('format') == 'IMAGE'
  end

  def feito?(id_crm)
    Redis::Alfred.with { |c| c.sismember(chave(:enviados), id_crm) || c.hexists(chave(:falhas), id_crm) || c.hexists(chave(:tentados), id_crm) }
  end

  def falhou(id_crm, motivo)
    Redis::Alfred.with do |c|
      c.hset(chave(:falhas), id_crm, motivo)
      c.expire(chave(:falhas), TTL.to_i)
    end
  end

  # Marca atômica antes da Meta. Falso = outra execução já tentou esta pessoa.
  def marcar_tentado(id_crm)
    Redis::Alfred.with do |c|
      nova = c.hsetnx(chave(:tentados), id_crm, INTERROMPIDO)
      c.expire(chave(:tentados), TTL.to_i)
      nova
    end
  end

  def enviou(id_crm)
    Redis::Alfred.with do |c|
      c.sadd(chave(:enviados), id_crm)
      c.expire(chave(:enviados), TTL.to_i)
    end
  end

  def enviar(inbox, sender, lote, pessoa)
    telefone = pessoa['contato'].to_s
    invalido = motivo_invalido(inbox, sender, pessoa, telefone)
    return recusar(lote, pessoa, invalido, invalido == OPTOUT ? Crm::Eventos::CODIGO_OPTOUT : nil) if invalido

    registrar_desfecho(lote, pessoa, *enviar_registrando(inbox, sender, lote, pessoa, telefone))
  end

  # Sem wamid e sem motivo: outra execução já tentou, nada a registrar. Incerto: fica só em 'tentados', sem evento
  # 'falha' (a pessoa pode ter recebido).
  def registrar_desfecho(lote, pessoa, wamid = nil, motivo = nil, incerto = nil)
    return aceito(lote, pessoa, wamid) if wamid.present?
    # A marca em 'tentados' já tem o prazo; só troca o motivo.
    return Redis::Alfred.hset(chave(:tentados), pessoa['id_crm'], motivo.start_with?('rede: ') ? motivo : SEM_RESPOSTA) if incerto
    return unless motivo

    # Recusa da Meta: o código dela. Sem código (conexão que nem abriu, erro no Chat antes da marca): com certeza não saiu.
    recusar(lote, pessoa, motivo.sub(/\Arede:/, 'conexao:'), motivo[/\A\d+(?=:)/] || Crm::Eventos::CODIGO_NAO_SAIU)
  end

  def aceito(lote, pessoa, wamid)
    enviou(pessoa['id_crm'])
    evento(lote, pessoa, "#{wamid}:aceito", tipo: 'aceito')
  end

  # Falha no resultado do lote e, com código, também o evento 'falha' (id fixo por disparo e pessoa: reenviar não duplica).
  def recusar(lote, pessoa, motivo, codigo)
    falhou(pessoa['id_crm'], motivo)
    evento(lote, pessoa, "disparo-#{@disparo_id}:#{pessoa['id_crm']}:falha", tipo: 'falha', codigo: codigo) if codigo
  end

  def evento(lote, pessoa, id, **campos)
    Crm::Eventos.push(:id_crm, { id: id, campanha: lote['campanha'], id_crm: pessoa['id_crm'], canal: 'whatsapp',
                                 em: Crm::Eventos.hora(Time.current), ref: "disparo-#{@disparo_id}", **campos })
  end

  # Motivo para não enviar (sem chamar a Meta), ou nil.
  def motivo_invalido(inbox, sender, pessoa, telefone)
    return 'telefone inválido' unless telefone.match?(Crm::Disparos::TELEFONE)
    return 'parâmetro inválido no corpo' unless sender.textos_fixos_validos?
    return 'parâmetro vazio no corpo' if sender.parametros_corpo(pessoa).any?(&:blank?)

    OPTOUT if optout?(inbox, telefone)
  end

  def optout?(inbox, telefone)
    inbox.account.contacts.where(phone_number: telefone).any? { |c| c.label_list.include?(Crm::Disparos::OPTOUT_LABEL) }
  end

  # Uma transação por pessoa. Aceito pela Meta: a mensagem fica no histórico já com o wamid, e o SendReplyJob
  # do after_create_commit não reenvia (mensagem com source_id). Recusado: rollback, para nenhuma mensagem
  # sem source_id ficar na conversa (o SendReplyJob tentaria mandá-la como texto).
  # A marca em 'tentados' vem imediatamente antes da Meta e não é desfeita pelo rollback.
  def enviar_registrando(inbox, sender, lote, pessoa, telefone)
    waid = telefone.delete('+')
    resultado = nil
    marcado = false
    ActiveRecord::Base.transaction do
      message = registrar_mensagem(inbox, sender, lote, pessoa, telefone)
      marcado = marcar_tentado(pessoa['id_crm'])
      raise ActiveRecord::Rollback unless marcado

      resultado = sender.call(waid, pessoa)
      raise ActiveRecord::Rollback if resultado.first.blank?

      message.update_column(:source_id, resultado.first) # rubocop:disable Rails/SkipsModelValidations
    end
    resultado
  rescue StandardError => e
    Rails.logger.error "CRM disparo #{@disparo_id} lote #{@lote}: erro ao registrar um envio (#{e.class})"
    return [nil, "erro no chat: #{e.class.name}"] unless marcado

    # Já marcado: com wamid a pessoa recebeu; sem wamid fica a confirmar.
    [resultado&.first, INTERROMPIDO, true]
  end

  # Contato + conversa + mensagem 'template' com additional_attributes.crm, para os eventos e para a IA.
  def registrar_mensagem(inbox, sender, lote, pessoa, telefone)
    contact_inbox = ContactInboxWithContactBuilder.new(
      source_id: telefone.delete('+'), inbox: inbox, contact_attributes: { name: pessoa['primeiro_nome'], phone_number: telefone }
    ).perform
    conversation = ConversationBuilder.new(params: ActionController::Parameters.new({}), contact_inbox: contact_inbox).perform
    conversation.messages.create!(
      account_id: inbox.account_id, inbox_id: inbox.id, message_type: :template, content_type: :text,
      content: conteudo(inbox, lote['whatsapp'] || {}, sender.parametros_corpo(pessoa)),
      additional_attributes: { 'crm' => { 'campanha' => lote['campanha'], 'id_crm' => pessoa['id_crm'], 'ref' => "disparo-#{@disparo_id}",
                                          'disparo_id' => @disparo_id, 'lote' => @lote } }
    )
  end

  # Texto do modelo (sincronizado da Meta na caixa) com as variáveis do corpo, para o histórico e a IA.
  def conteudo(inbox, whatsapp, parametros)
    texto = componente(inbox, whatsapp, 'BODY')&.dig('text')
    return "[modelo #{whatsapp['modelo']}]" if texto.blank?

    parametros.each_with_index.reduce(texto) { |acc, (valor, i)| acc.gsub("{{#{i + 1}}}", valor) }
  end

  def componente(inbox, whatsapp, tipo)
    modelo = Array(inbox.channel.message_templates).find { |t| t['name'] == whatsapp['modelo'] && t['language'] == whatsapp['idioma'] }
    Array(modelo&.dig('components')).find { |c| c['type'] == tipo }
  end

  # [quantos foram enviados, falhas]. A confirmar = tentados sem envio nem falha: vão em falhas com o 'rede: ...' da marca.
  def desfechos
    ids, falhas, tentados = Redis::Alfred.with { |c| [c.smembers(chave(:enviados)), c.hgetall(chave(:falhas)), c.hgetall(chave(:tentados))] }
    [ids.size, tentados.except(*ids).merge(falhas)]
  end

  def gravar_resultado
    enviados, falhas = desfechos
    corpo = { enviados: enviados, ids_executor: enviados, falhas: falhas.map { |id_crm, motivo| { id_crm: id_crm, motivo: motivo } } }
    response = HTTParty.post(Crm::Disparos.resultado_url(@disparo_id, @lote), headers: Crm::Disparos.headers, body: corpo.to_json, timeout: 30)
    raise ResultadoNaoGravado, "HTTP #{response.code}" if response.code >= 500

    Redis::Alfred.set(chave(:resultado), response.code, ex: TTL.to_i)
    Rails.logger.info "CRM disparo #{@disparo_id} lote #{@lote}: #{enviados} enviados, #{falhas.size} falhas (resultado HTTP #{response.code})"
  end
end
