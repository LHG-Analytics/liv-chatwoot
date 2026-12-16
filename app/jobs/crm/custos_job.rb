# LIV (resultado automático, item d): 1 vez por dia, às 06h de Brasília, manda ao CRM o custo da Meta dos últimos 3 dias
# de cada marca do mapa (Crm::Caixas, CRM_CAIXA_POR_MARCA). Uma marca com erro na Meta não impede as outras.
# Log só com contagens, total de custo por dia e recusas; nada de token.
class Crm::CustosJob < ApplicationJob
  queue_as :campaign

  def perform
    return unless Crm::Eventos.enabled?

    inicio, fim = Crm::Custos.janela
    linhas = Crm::Caixas.por_marca.flat_map { |marca, caixa| linhas(marca, caixa, inicio, fim) }
    return Rails.logger.info("CRM custos: nenhuma linha da Meta de #{inicio.to_date} a #{fim.to_date - 1}") if linhas.empty?

    registrar(linhas, Crm::Custos.enviar(linhas))
  rescue Crm::Custos::Erro, Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNREFUSED => e
    Rails.logger.error "CRM custos: envio falhou (#{e.class}: #{e.message.to_s[0, 120]})"
  end

  private

  def registrar(linhas, total)
    Rails.logger.info "CRM custos: #{linhas.size} linhas, gravados=#{total[:gravados]} atualizados=#{total[:atualizados]} " \
                      "recusados=#{total[:recusados].size} | #{por_dia(linhas)}"
    total[:recusados].first(20).each { |r| Rails.logger.warn "CRM custos: linha #{r[:i]} recusada (#{r[:motivo][0, 120]})" }
  end

  def linhas(marca, caixa, inicio, fim)
    channel = Inbox.find_by(id: caixa)&.channel
    return [] unless channel.is_a?(Channel::Whatsapp)

    Crm::Custos.linhas(channel, marca, inicio, fim)
  rescue StandardError => e
    Rails.logger.error "CRM custos #{marca}: leitura na Meta falhou (#{e.class}: #{e.message.to_s[0, 120]})"
    []
  end

  # "liv 2026-12-13=12.3456 USD ..." (custo somado por marca e dia).
  def por_dia(linhas)
    linhas.group_by { |l| [l[:marca], l[:dia], l[:moeda]] }.sort.map do |(marca, dia, moeda), grupo|
      "#{marca} #{dia}=#{grupo.sum { |l| l[:custo].to_d }.round(4).to_f} #{moeda}"
    end.join(' ')
  end
end
