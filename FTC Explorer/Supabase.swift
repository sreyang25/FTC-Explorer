import Foundation
import Supabase

let supabase = SupabaseClient(
    supabaseURL: URL(string: "https://xzjzznruydquoconvhfu.supabase.co")!,
    supabaseKey: "sb_publishable_4RjbzHUEXGKqqHguPMeFVQ_nSB3WSbz"
)

func testSupabaseConnection() async {
    do {
        let response = try await supabase
            .from("teams")
            .select("id, name, location")
            .execute()

        let result = String(
            data: response.data,
            encoding: .utf8
        ) ?? "No data"

        print("SUPABASE SUCCESS: \(result)")

    } catch {
        print("SUPABASE ERROR: \(error)")
    }
}
