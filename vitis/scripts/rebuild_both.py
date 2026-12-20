import vitis
client = vitis.create_client()
client.set_workspace(path=r"C:\adas_vitis_ws\ws")
s1 = client.get_component(name="gpio_test").build()
s2 = client.get_component(name="adas_pipeline_app").build()
print(f"REBUILD_STATUS: gpio_test={s1} adas_pipeline_app={s2}")
vitis.dispose()
