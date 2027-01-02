require "builder"

module Rewards
  class PayoutWorkbook
    HEADINGS = [ "Participant", "Institution", "Cash balance (INR)", "UPI ID", "Status", "Paid amount (INR)",
      "Payout date", "Reference", "Remarks", "Campaigns" ].freeze

    def initialize(report)
      @report = report
    end

    def call
      xml = Builder::XmlMarkup.new
      xml.instruct! :xml, encoding: "UTF-8"
      xml.instruct! :"mso-application", progid: "Excel.Sheet"
      xml.Workbook("xmlns" => "urn:schemas-microsoft-com:office:spreadsheet", "xmlns:ss" => "urn:schemas-microsoft-com:office:spreadsheet") do
        worksheet(xml, "Eligible", eligible_rows)
        worksheet(xml, "Payouts", history_rows)
      end
    end

    private

    def eligible_rows
      Enumerator.new do |rows|
        @report.eligible.find_each do |wallet|
          rows << [ wallet.participant_name, wallet.institute_name, rupees(wallet.cash_balance), "", "Eligible", nil, nil, nil, nil, nil ]
        end
      end
    end

    def history_rows
      Enumerator.new do |rows|
        @report.history.find_in_batches(batch_size: 200) do |payouts|
          balances = @report.balances(payouts.map(&:wallet_id))
          payouts.each do |payout|
            wallet = payout.wallet
            campaigns = payout.allocations.map { |allocation| allocation.ledger_entry.card.campaign_version.name }.uniq.join(", ")
            rows << [ wallet.participant_name, wallet.institute_name, rupees(balances.fetch(wallet.id, 0)), "",
              payout.status.humanize, payout.status == "paid" ? rupees(payout.amount) : nil, payout.paid_on, payout.reference, payout.remarks, campaigns ]
          end
        end
      end
    end

    def worksheet(xml, name, rows)
      iterator = rows.each
      first = iterator.next
      number = 0
      loop do
        number += 1
        xml.Worksheet("ss:Name" => (number == 1 ? name : "#{name} #{number}")) do
          xml.Table do
            row(xml, HEADINGS)
            65_535.times do
              break unless first

              row(xml, first)
              first = next_row(iterator)
            end
          end
        end
        break unless first
      end
    rescue StopIteration
      xml.Worksheet("ss:Name" => name) { xml.Table { row(xml, HEADINGS) } }
    end

    def next_row(iterator)
      iterator.next
    rescue StopIteration
      nil
    end

    def row(xml, values)
      xml.Row do
        values.each do |value|
          xml.Cell do
            # Explicit string cells keep names, references, and remarks as literal data in Excel.
            text = value.is_a?(BigDecimal) ? value.to_s("F") : value.to_s
            xml.Data(text.gsub(/[\x00-\x08\x0b\x0c\x0e-\x1f]/, ""), "ss:Type" => (value.is_a?(Numeric) ? "Number" : "String"))
          end
        end
      end
    end

    def rupees(paise)
      BigDecimal(paise.to_s) / 100
    end
  end
end
