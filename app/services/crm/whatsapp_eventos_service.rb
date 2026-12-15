# LIV: transforma o webhook da Meta (já processado pelo Webhooks::WhatsappEventsJob) em eventos do CRM.
# Porte do Crm::WhatsappEventosService do Chat LHG, mesmo contrato (POST /api/campanhas/eventos, Bearer CRM_EVENTOS_TOKEN):
# - Status sent/delivered/read/failed de mensagem de campanha do CRM (additional_attributes.crm, gravado pelo executor
#   do 5a) → 'enviado'/'entregue'/'lido'/'falha'. O 'aceito' já sai do executor no envio. A falha leva SEMPRE o
#   'codigo' da Meta (errors[0].code; 'sem_retorno_meta' se faltar). 131026 e 131050 bloqueiam o contato no CRM.
# - Mensagem do cliente:
#   - SALIR (Crm::Eventos.saida?): etiqueta optout-promocoes no contato SEMPRE (campanhas pulam) e evento 'saiu':
#     com id_crm se houve campanha do CRM nos últimos 7 dias nesta caixa, senão por telefone, como 'fora-de-campanha'
#     com a marca da caixa (CRM_CAIXA_POR_MARCA). A IA não recebe o SALIR (AgentBotListener);
#   - qualquer outra: 'respondeu' da campanha do CRM dos últimos 7 dias, sem o conteúdo.
# Idempotência: o id do evento é fixo ("<wamid>:<tipo>"), o CRM ignora repetidos (a Meta reenvia status).
# Erros aqui nunca derrubam o processamento da mensagem.
class Crm::WhatsappEventosService
  pattr_initialize [:channel!, :params!]

  STATUS_TIPO = { 'sent' => 'enviado', 'delivered' => 'entregue', 'read' => 'lido', 'failed' => 'falha' }.freeze

  def perform
    if value[:statuses].present?
      value[:statuses].each { |status| process_status(status) }
    elsif value[:messages].present?
      process_inbound(value[:messages].first)
    end
  rescue StandardError => e
    Rails.logger.error "CRM eventos: #{e.class}: #{e.message}"
  end

  private

  def value
    @value ||= (params.dig(:entry, 0, :changes, 0, :value) || params).with_indifferent_access
  end

  def process_status(status)
    return unless Crm::Eventos.enabled?

    tipo = STATUS_TIPO[status[:status]]
    crm = tipo && campanha_do_wamid(status[:id])
    return if crm.blank?

    evento = evento_id_crm(crm, "#{status[:id]}:#{tipo}", tipo, Time.zone.at(status[:timestamp].to_i))
    evento[:codigo] = Crm::Eventos.codigo_falha(status.dig(:errors, 0, :code)) if tipo == 'falha'
    Crm::Eventos.push(:id_crm, evento)
  end

  def campanha_do_wamid(wamid)
    Message.find_by(source_id: wamid, inbox_id: channel.inbox.id)&.additional_attributes&.dig('crm')
  end

  def process_inbound(payload)
    message = Message.find_by(source_id: payload[:id], inbox_id: channel.inbox.id)
    return if message.blank? || !message.incoming?

    contact = message.conversation.contact
    saiu = Crm::Eventos.saida?(texto(payload))
    contact.add_labels([Crm::Disparos::OPTOUT_LABEL]) if saiu
    push_inbound(contact, message, saiu) if Crm::Eventos.enabled?
  end

  def push_inbound(contact, message, saiu)
    campanha = ultima_campanha_crm(message)
    if campanha
      tipo = saiu ? 'saiu' : 'respondeu'
      Crm::Eventos.push(:id_crm, evento_id_crm(campanha.additional_attributes['crm'], "#{campanha.source_id}:#{tipo}", tipo, message.created_at))
    elsif saiu
      push_saiu_fora_de_campanha(contact, message)
    end
  end

  def texto(payload)
    payload.dig(:text, :body) || payload.dig(:button, :text) || payload.dig(:interactive, :button_reply, :title)
  end

  # Última mensagem de campanha do CRM enviada (com wamid) a esse contato nesta caixa, há no máximo 7 dias.
  def ultima_campanha_crm(message)
    Message.joins(:conversation)
           .where(conversations: { contact_id: message.conversation.contact_id }, inbox_id: channel.inbox.id, message_type: :template)
           .where('messages.created_at >= ? AND messages.created_at <= ?', message.created_at - Crm::Eventos::JANELA_RESPOSTA, message.created_at)
           .where("messages.additional_attributes -> 'crm' IS NOT NULL")
           .where.not(source_id: nil)
           .order(created_at: :desc).first
  end

  def push_saiu_fora_de_campanha(contact, message)
    return if contact.phone_number.blank?

    evento = { id: "#{message.source_id}:saiu", campanha: 'fora-de-campanha', telefone_e164: contact.phone_number,
               canal: 'whatsapp', tipo: 'saiu', em: Crm::Eventos.hora(message.created_at), marca: Crm::Caixas.marca_da_caixa(channel.inbox.id) }
    Crm::Eventos.push(:contato, evento.compact)
  end

  def evento_id_crm(crm, id, tipo, time)
    { id: id, campanha: crm['campanha'], id_crm: crm['id_crm'], canal: 'whatsapp', tipo: tipo,
      em: Crm::Eventos.hora(time), ref: crm['ref'].to_s }
  end
end
