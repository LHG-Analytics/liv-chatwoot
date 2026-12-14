# LIV: CRM das campanhas. Só funciona com CRM_EVENTOS_TOKEN no ambiente.
#   bundle exec rake 'liv:crm:modelos'  # reenvia ao CRM todos os modelos de cada caixa (com marca e caixa)
#   bundle exec rake 'liv:crm:fila'     # eventos esperando envio ao CRM
namespace :liv do
  namespace :crm do
    desc 'Reenvia ao CRM todos os modelos de WhatsApp de cada caixa do mapa de marcas (com marca e caixa)'
    task modelos: :environment do
      abort 'CRM_EVENTOS_TOKEN ausente: nada seria enviado ao CRM' unless Crm::Eventos.enabled?

      Crm::ModelosSyncJob.perform_now(true)
      puts 'Modelos reenviados ao CRM (ver o log "CRM modelos <marca>: N enviados")'
    end

    desc 'Eventos do CRM esperando envio'
    task fila: :environment do
      Crm::Eventos::LISTS.each { |tipo, key| puts "#{tipo}: #{Redis::Alfred.llen(key)}" }
    end
  end
end
