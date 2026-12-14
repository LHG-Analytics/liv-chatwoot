# LIV (A2): a cada 10 min, manda ao CRM o status dos modelos de WhatsApp que mudaram em cada caixa do mapa de
# marcas (Crm::Caixas, env CRM_CAIXA_POR_MARCA), com a marca e a caixa, para o CRM ligar cada modelo à unidade.
# A 1ª rodada manda todos, inclusive os já aprovados. Reserva do webhook da Meta, que chega por WABA.
class Crm::ModelosSyncJob < ApplicationJob
  queue_as :campaign

  # tudo: true reenvia todos os modelos (rake liv:crm:modelos).
  def perform(tudo = false) # rubocop:disable Style/OptionalBooleanParameter
    return unless Crm::Eventos.enabled?

    Crm::Caixas.por_marca.uniq { |_marca, caixa| caixa }.each { |marca, caixa| sincronizar(marca, caixa, tudo) }
  end

  private

  def sincronizar(marca, caixa, tudo)
    channel = Inbox.find_by(id: caixa)&.channel
    return unless channel.is_a?(Channel::Whatsapp)

    total = Crm::ModelosStatus.sincronizar(channel, marca, tudo: tudo)
    Rails.logger.info "CRM modelos #{marca}: #{total} enviados" if total.positive?
  rescue StandardError => e
    Rails.logger.error "CRM modelos #{marca}: sincronização falhou (#{e.class}: #{e.message.to_s[0, 120]})"
  end
end
