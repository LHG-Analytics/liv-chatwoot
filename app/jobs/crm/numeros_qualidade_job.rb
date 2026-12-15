# LIV (resultado automático, item a): de hora em hora, e logo depois do webhook phone_number_quality_update da Meta,
# manda ao CRM a qualidade e o limite diário do número de cada marca do mapa (Crm::Caixas, CRM_CAIXA_POR_MARCA).
# Uma marca com erro na Meta não impede as outras; nada de token ou telefone em log.
class Crm::NumerosQualidadeJob < ApplicationJob
  queue_as :campaign

  def perform
    return unless Crm::Eventos.enabled?

    itens = Crm::Caixas.por_marca.filter_map { |marca, caixa| item(marca, caixa) }
    return if itens.empty?

    codigo = Crm::NumerosQualidade.enviar(itens)
    Rails.logger.info "CRM números: #{itens.map { |i| "#{i[:marca]}=#{i[:qualidade]}/#{i[:limite_diario] || '-'}" }.join(' ')} (HTTP #{codigo})"
  rescue Crm::NumerosQualidade::Erro, Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNREFUSED => e
    Rails.logger.error "CRM números: envio falhou (#{e.class}: #{e.message.to_s[0, 120]})"
  end

  private

  def item(marca, caixa)
    channel = Inbox.find_by(id: caixa)&.channel
    return unless channel.is_a?(Channel::Whatsapp)

    Crm::NumerosQualidade.item(channel, marca)
  rescue StandardError => e
    Rails.logger.error "CRM números #{marca}: leitura na Meta falhou (#{e.class}: #{e.message.to_s[0, 120]})"
    nil
  end
end
