# LIV: ritmo de envio de campanha por caixa (número de WhatsApp): no máximo CAMPAIGN_SENDS_PER_MINUTE
# envios por minuto pela caixa. Hoje só o disparo do CRM (5a) usa; a campanha do Chatwoot entra no porte dos lotes.
module Whatsapp::CampaignThrottle
  RATE_KEY = 'liv:campaign_rate:%<inbox_id>d:%<minute>d'.freeze

  module_function

  def per_minute
    ENV.fetch('CAMPAIGN_SENDS_PER_MINUTE', 300).to_i
  end

  # Reserva 1 envio no minuto corrente da caixa; false se o minuto já está cheio.
  def take_slot!(inbox_id)
    key = format(RATE_KEY, inbox_id: inbox_id, minute: Time.now.to_i / 60)
    count = Redis::Alfred.incr(key)
    Redis::Alfred.expire(key, 120) if count == 1
    count <= per_minute
  end

  def seconds_to_next_minute
    60 - (Time.now.to_i % 60)
  end
end
